import AppKit
import ApplicationServices
import Foundation
import LatticeCore
import LatticeSystem
import Observation

/// Visual drop action kind displayed by DropHighlightOverlay while dragging a window.
public enum DropActionKind: String, Sendable {
    case swap
    case stack
    case moveToScreen
    case splitNewTile
}

/// Overlay state for an active window drop target in AppKit coordinates.
public struct DropHighlightState: Equatable, Sendable {
    public var frameAppKit: Rect
    public var caption: String
    public var kind: DropActionKind

    public init(frameAppKit: Rect, caption: String, kind: DropActionKind) {
        self.frameAppKit = frameAppKit
        self.caption = caption
        self.kind = kind
    }
}

/// Central coordinator bridging macOS window events, mouse drags, layout calculations, and UI state.
@MainActor
@Observable
public final class TilingController {
    public let preferences: PreferencesStore
    public let permissionManager: PermissionManager

    public private(set) var displays: [DisplayInfo] = []
    public private(set) var activeDisplayID: DisplayID?
    public private(set) var focusedWindow: ManagedWindow?
    public private(set) var focusedAppBundleID: String?
    public private(set) var focusedAppName: String?
    public private(set) var lastOverflowWindowNames: [String] = []
    /// Focused tiled window rect in AppKit coordinates for BorderOverlayController.
    public private(set) var borderTargetRect: Rect?
    public private(set) var focusedStackBadge: TileStackBadge?
    public private(set) var focusedStackWindows: [ManagedWindow] = []
    public private(set) var stackedTileOverlays: [StackedTileOverlayItem] = []
    public private(set) var isOverviewVisible = false
    public private(set) var overviewSnapshot: OverviewSnapshot?
    public private(set) var shortcutConflicts: [HotKeyAction: ShortcutConflict] = [:]
    public private(set) var setupShortcutConflicts: [UUID: ShortcutConflict] = [:]
    public private(set) var lastAppliedSetupID: UUID?
    public private(set) var setupStatusMessage: String?
    public private(set) var isScreenLocked = false
    public private(set) var isStageManagerEnabled = false
    public var stageManagerWarningDismissed = false
    public private(set) var isFocusedWindowZoomed = false
    public private(set) var dropHighlight: DropHighlightState?
    public private(set) var isDragging = false
    public private(set) var isRunning = false

    private var workspaceState: WorkspaceState
    private let accessibilityClient: AccessibilityClient
    private let enumerator: WindowEnumerator
    private let observer: WindowObserver
    private let mouseMonitor: MouseMonitor
    private let hotKeyCenter: HotKeyCenter
    private let liveFramePusher = LiveFramePusher()

    private var lastSnapshot: WindowSnapshot?
    private var lastWindowLookup: [WindowID: ManagedWindow] = [:]
    private var lastResultsByDisplay: [DisplayID: LayoutResult] = [:]
    private var settleRecheckTask: Task<Void, Never>?
    private var spaceChangeCooldownTask: Task<Void, Never>?
    private var unlockCooldownTask: Task<Void, Never>?
    private var titleGraceTask: Task<Void, Never>?
    private var pendingSetupCleanupTask: Task<Void, Never>?
    private var setupStatusClearTask: Task<Void, Never>?
    private var isHotKeyRecordingSuspended = false
    private var failedHotKeyRegistrations: Set<HotKeyAction> = []
    private var failedCustomHotKeyRegistrations: Set<String> = []
    private var centeredFloatPositionedIDs: Set<WindowID> = []
    private var pendingTitleRuleDeadlines: [WindowID: Date] = [:]
    private var pendingSetupTargets: [PendingSetupWindowTarget] = []
    private var pendingSetupExpiry: Date?
    private var pinnedDisplayOverrides: [WindowID: (displayID: DisplayID, deadline: Date)] = [:]
    private var dragSession: DragSession?
    private var cardDragSession: CardDragSession?

    private struct DropTarget {
        let displayID: DisplayID
        let targetSlot: Int?
        let kind: DropActionKind
        let axRect: Rect
        let caption: String
    }

    private enum DragKind {
        case undecided
        case moving
        case resizing
    }

    private struct DragSession {
        let windowID: WindowID
        let displayID: DisplayID
        let slotIndex: Int?
        let isResizeEdgeHit: Bool
        let isOverflowFloat: Bool
        let initialFrame: Rect
        var kind: DragKind
        var lastSampleTime: Date
        var pendingDropTarget: DropTarget?
        var pendingSplitWeights: SplitWeights?
        var activeResizeEdges: ResizeEdges = []
        var resizeAnchorMouseAX: Point?
        var resizeAnchorFrame: Rect?
        var lastPreviewedFrames: [WindowID: Rect] = [:]
    }

    private struct CardDragSession {
        let windowID: WindowID
        let sourceDisplayID: DisplayID
        let sourceSlotIndex: Int
        var pendingDropTarget: DropTarget?
    }

    public init(
        preferences: PreferencesStore = PreferencesStore(),
        permissionManager: PermissionManager = PermissionManager()
    ) {
        self.preferences = preferences
        self.permissionManager = permissionManager
        self.workspaceState = WorkspaceState(
            defaultLayoutMode: preferences.preferences.defaultLayoutMode,
            defaultMaxTiles: preferences.preferences.tilingConfig.defaultMaxTiles
        )
        self.accessibilityClient = AccessibilityClient()
        self.enumerator = WindowEnumerator(accessibility: accessibilityClient)
        self.observer = WindowObserver()
        self.mouseMonitor = MouseMonitor()
        self.hotKeyCenter = HotKeyCenter()

        self.observer.onEvent = { [weak self] event in
            self?.handleSystemEvent(event)
        }
        self.hotKeyCenter.onAction = { [weak self] action in
            self?.handleHotKey(action)
        }
        self.hotKeyCenter.onCustomKey = { [weak self] storageKey in
            self?.handleCustomHotKey(storageKey)
        }
        self.mouseMonitor.onMouseDown = { [weak self] point in
            self?.handleMouseDown(at: point)
        }
        self.mouseMonitor.onMouseDragged = { [weak self] point, modifiers in
            self?.handleMouseDragged(at: point, modifiers: modifiers)
        }
        self.mouseMonitor.onMouseUp = { [weak self] point, modifiers in
            self?.handleMouseUp(at: point, modifiers: modifiers)
        }
        self.mouseMonitor.onFlagsChanged = { [weak self] modifiers in
            self?.handleFlagsChanged(modifiers)
        }
        self.permissionManager.onBecameTrusted = { [weak self] in
            self?.startIfReady()
        }
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true

        applyHotKeyRegistrations()
        refreshStageManagerStatus()
        startIfReady()
    }

    public func stop() {
        isRunning = false
        settleRecheckTask?.cancel()
        settleRecheckTask = nil
        spaceChangeCooldownTask?.cancel()
        spaceChangeCooldownTask = nil
        unlockCooldownTask?.cancel()
        unlockCooldownTask = nil
        titleGraceTask?.cancel()
        titleGraceTask = nil
        pendingSetupCleanupTask?.cancel()
        pendingSetupCleanupTask = nil
        setupStatusClearTask?.cancel()
        setupStatusClearTask = nil
        if dragSession != nil {
            liveFramePusher.endSessionAndWait()
        }
        dragSession = nil
        centeredFloatPositionedIDs.removeAll()
        pendingTitleRuleDeadlines.removeAll()
        pendingSetupTargets.removeAll()
        pendingSetupExpiry = nil
        pinnedDisplayOverrides.removeAll()
        setupStatusMessage = nil
        isScreenLocked = false
        isHotKeyRecordingSuspended = false
        observer.stop()
        mouseMonitor.stop()
        hotKeyCenter.unregisterAll()
        borderTargetRect = nil
        stackedTileOverlays = []
        isOverviewVisible = false
        overviewSnapshot = nil
        cardDragSession = nil
        dropHighlight = nil
        isDragging = false
    }

    public var currentLayoutMode: LayoutMode {
        guard let displayID = activeDisplayID else {
            return preferences.preferences.defaultLayoutMode
        }
        return preferences.layoutMode(for: displayID)
    }

    public var currentMaxTiles: Int {
        guard let displayID = activeDisplayID else {
            return preferences.preferences.tilingConfig.defaultMaxTiles
        }
        return preferences.maxTiles(for: displayID)
    }

    public var isFocusedAppFloatingByRule: Bool {
        guard let bundleID = focusedAppBundleID else { return false }
        return preferences.preferences.floatRules.contains {
            $0.isEnabled && $0.bundleID == bundleID && ($0.titleContains?.isEmpty ?? true)
        }
    }

    public var isFocusedWindowTempFloating: Bool {
        guard let focusedWindow else { return false }
        return workspaceState.tempFloatingIDs.contains(focusedWindow.id)
    }

    public var canUnstackFocusedWindow: Bool {
        guard let focused = focusedWindow,
              let badge = focusedStackBadge,
              badge.totalCount > 1
        else {
            return false
        }
        let ws = workspaceState.workspace(for: focused.displayID)
        return ws.tiles.count < maxTiles(for: focused.displayID)
    }

    public func isDisplayEnabled(_ displayID: DisplayID) -> Bool {
        preferences.isDisplayEnabled(displayID)
    }

    public func toggleDisplayEnabled(_ displayID: DisplayID) {
        let next = !preferences.isDisplayEnabled(displayID)
        preferences.setDisplayEnabled(next, for: displayID)
        retileAll()
    }

    public func setDisplayEnabled(_ enabled: Bool, for displayID: DisplayID) {
        preferences.setDisplayEnabled(enabled, for: displayID)
        retileAll()
    }

    public func layoutMode(for displayID: DisplayID) -> LayoutMode {
        preferences.layoutMode(for: displayID)
    }

    public func maxTiles(for displayID: DisplayID) -> Int {
        let mode = layoutMode(for: displayID)
        let stored = preferences.maxTiles(for: displayID)
        let range = supportedTileRange(for: displayID, mode: mode)
        return min(range.upperBound, max(range.lowerBound, stored))
    }

    public func supportedTileRange(for displayID: DisplayID, mode: LayoutMode? = nil) -> ClosedRange<Int> {
        let resolvedMode = mode ?? layoutMode(for: displayID)
        guard let display = displays.first(where: { $0.id == displayID }) else {
            return 1...5
        }
        return LayoutEngine.supportedTileRange(for: resolvedMode, bounds: display.visibleFrame)
    }

    public func presetDescription(for displayID: DisplayID) -> String {
        guard let display = displays.first(where: { $0.id == displayID }) else {
            return ""
        }
        let mode = layoutMode(for: displayID)
        let count = maxTiles(for: displayID)
        return LayoutEngine.presetSummary(mode: mode, tileCount: count, bounds: display.visibleFrame)
    }

    public func windowCount(on displayID: DisplayID) -> Int {
        lastWindowLookup.values.filter { $0.displayID == displayID }.count
    }

    public func setLayoutMode(_ mode: LayoutMode, for displayID: DisplayID? = nil) {
        let targetDisplay = displayID ?? activeDisplayID ?? displays.first?.id
        guard let targetDisplay else { return }
        preferences.setLayoutMode(mode, for: targetDisplay)
        workspaceState.setLayout(mode, for: targetDisplay)
        if mode == .free {
            lastResultsByDisplay[targetDisplay] = nil
        }
        retileAll()
    }

    public func setMaxTiles(_ limit: Int, for displayID: DisplayID? = nil) {
        let targetDisplay = displayID ?? activeDisplayID ?? displays.first?.id
        guard let targetDisplay else { return }
        let clamped = min(5, max(1, limit))
        preferences.setMaxTiles(clamped, for: targetDisplay)
        workspaceState.setMaxTiles(clamped, for: targetDisplay)
        retileAll()
    }

    public func resetSplits(for displayID: DisplayID) {
        preferences.resetSplitWeights(for: displayID)
        workspaceState.resetSplitWeights(
            for: displayID,
            defaultSideRatio: preferences.preferences.tilingConfig.sideMainRatio
        )
        retileAll()
    }

    public func resetCurrentScreenSplits() {
        guard let targetDisplay = activeDisplayID ?? displays.first?.id else { return }
        resetSplits(for: targetDisplay)
    }

    public func togglePause() {
        preferences.preferences.isPaused.toggle()
        if preferences.preferences.isPaused {
            settleRecheckTask?.cancel()
            lastOverflowWindowNames = []
            borderTargetRect = nil
            focusedStackBadge = nil
            focusedStackWindows = []
            stackedTileOverlays = []
            closeOverview()
            dropHighlight = nil
        } else {
            retileAll()
        }
    }

    public func toggleFloatFocusedApp() {
        guard let bundleID = focusedAppBundleID else { return }
        if isFocusedAppFloatingByRule {
            preferences.removeFloatRules(forBundleID: bundleID)
        } else {
            preferences.addFloatRule(
                bundleID: bundleID,
                appName: focusedAppName ?? bundleID
            )
        }
        retileAll()
    }

    public func toggleTempFloatFocusedWindow() {
        guard let id = focusedWindow?.id else { return }
        workspaceState.toggleTempFloat(id)
        retileAll()
    }

    public func setHotKeysEnabled(_ enabled: Bool) {
        preferences.preferences.hotKeysEnabled = enabled
        applyHotKeyRegistrations()
    }

    public func shortcut(for action: HotKeyAction) -> ShortcutCombo? {
        preferences.shortcut(for: action.storageKey, default: action.defaultShortcut)
    }

    public func isShortcutCustomized(_ action: HotKeyAction) -> Bool {
        preferences.preferences.customShortcuts[action.storageKey] != nil
            || preferences.preferences.disabledShortcutActions.contains(action.storageKey)
    }

    public func setShortcut(_ combo: ShortcutCombo?, for action: HotKeyAction) {
        preferences.setShortcut(combo, for: action.storageKey, default: action.defaultShortcut)
        applyHotKeyRegistrations()
    }

    public func resetShortcut(for action: HotKeyAction) {
        preferences.resetShortcut(for: action.storageKey)
        applyHotKeyRegistrations()
    }

    public func resetAllShortcuts() {
        preferences.resetAllShortcuts()
        applyHotKeyRegistrations()
    }

    public func suspendHotKeysForRecording(_ suspended: Bool) {
        guard isHotKeyRecordingSuspended != suspended else { return }
        isHotKeyRecordingSuspended = suspended
        applyHotKeyRegistrations()
    }

    public func refreshShortcutConflicts() {
        recomputeShortcutConflicts()
    }

    public func refreshStageManagerStatus() {
        let enabled = SystemEnvironment.isStageManagerEnabled()
        if !enabled {
            stageManagerWarningDismissed = false
        }
        isStageManagerEnabled = enabled
    }

    private func applyHotKeyRegistrations() {
        guard preferences.preferences.hotKeysEnabled, !isHotKeyRecordingSuspended else {
            hotKeyCenter.unregisterAll()
            failedHotKeyRegistrations = []
            failedCustomHotKeyRegistrations = []
            recomputeShortcutConflicts()
            return
        }

        var bindings: [HotKeyAction: ShortcutCombo] = [:]
        for action in HotKeyAction.allCases {
            if let combo = shortcut(for: action) {
                bindings[action] = combo
            }
        }
        var customBindings: [String: ShortcutCombo] = [:]
        for setup in preferences.setups {
            if let combo = setup.shortcut {
                customBindings[setup.shortcutStorageKey] = combo
            }
        }

        let result = hotKeyCenter.register(bindings: bindings, customBindings: customBindings)
        failedHotKeyRegistrations = result.failedActions
        failedCustomHotKeyRegistrations = result.failedCustomKeys
        recomputeShortcutConflicts()
    }

    private func recomputeShortcutConflicts() {
        var stringBindings: [String: ShortcutCombo] = [:]
        var actionTitles: [String: String] = [:]
        for action in HotKeyAction.allCases {
            actionTitles[action.storageKey] = action.title
            if let combo = shortcut(for: action) {
                stringBindings[action.storageKey] = combo
            }
        }
        for setup in preferences.setups {
            let key = setup.shortcutStorageKey
            actionTitles[key] = "工作组合「\(setup.name)」"
            if let combo = setup.shortcut {
                stringBindings[key] = combo
            }
        }

        let duplicates = ShortcutConflictChecker.findInternalDuplicates(
            bindings: stringBindings,
            actionTitles: actionTitles
        )
        let systemHotKeys = SystemHotKeyScanner.readEnabledSystemHotKeys()

        var resolved: [HotKeyAction: ShortcutConflict] = [:]
        for action in HotKeyAction.allCases {
            if let dup = duplicates[action.storageKey] {
                resolved[action] = dup
            } else if let combo = shortcut(for: action),
                      let sysConflict = ShortcutConflictChecker.matchSystemHotKey(combo: combo, systemHotKeys: systemHotKeys)
            {
                resolved[action] = sysConflict
            } else if failedHotKeyRegistrations.contains(action) {
                resolved[action] = ShortcutConflict(
                    kind: .registrationFailed,
                    message: "全局快捷键注册失败（可能已被其它应用占用）"
                )
            }
        }
        shortcutConflicts = resolved

        var resolvedSetups: [UUID: ShortcutConflict] = [:]
        for setup in preferences.setups {
            let key = setup.shortcutStorageKey
            if let dup = duplicates[key] {
                resolvedSetups[setup.id] = dup
            } else if let combo = setup.shortcut,
                      let sysConflict = ShortcutConflictChecker.matchSystemHotKey(combo: combo, systemHotKeys: systemHotKeys)
            {
                resolvedSetups[setup.id] = sysConflict
            } else if failedCustomHotKeyRegistrations.contains(key) {
                resolvedSetups[setup.id] = ShortcutConflict(
                    kind: .registrationFailed,
                    message: "全局快捷键注册失败（可能已被其它应用占用）"
                )
            }
        }
        setupShortcutConflicts = resolvedSetups
    }

    // MARK: - Work Setups (工作组合)

    public var setups: [WorkspaceSetup] {
        preferences.setups
    }

    @discardableResult
    public func captureCurrentSetup(
        name: String,
        iconName: String = "rectangle.3.group",
        launchMissingApps: Bool = true
    ) -> WorkspaceSetup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "工作组合 \(preferences.setups.count + 1)" : trimmed
        let snapshots = captureDisplaySnapshots()
        let setup = WorkspaceSetup(
            name: resolvedName,
            iconName: iconName,
            displays: snapshots,
            launchMissingApps: launchMissingApps
        )
        preferences.addSetup(setup)
        lastAppliedSetupID = setup.id
        flashSetupStatus("已保存组合「\(setup.name)」")
        return setup
    }

    public func overwriteSetupWithCurrentState(id: UUID) {
        guard var existing = preferences.setups.first(where: { $0.id == id }) else { return }
        existing.displays = captureDisplaySnapshots()
        existing.updatedAt = Date()
        preferences.updateSetup(existing)
        lastAppliedSetupID = existing.id
        flashSetupStatus("已用当前多屏状态更新「\(existing.name)」")
    }

    public func updateSetupMetadata(
        id: UUID,
        name: String,
        iconName: String,
        launchMissingApps: Bool
    ) {
        preferences.renameSetup(
            id: id,
            name: name,
            iconName: iconName,
            launchMissingApps: launchMissingApps
        )
        recomputeShortcutConflicts()
    }

    public func deleteSetup(id: UUID) {
        let deletedName = preferences.setups.first(where: { $0.id == id })?.name
        preferences.removeSetup(id: id)
        if lastAppliedSetupID == id {
            lastAppliedSetupID = nil
        }
        applyHotKeyRegistrations()
        if let deletedName {
            flashSetupStatus("已删除组合「\(deletedName)」")
        }
    }

    public func setSetupShortcut(_ combo: ShortcutCombo?, for id: UUID) {
        preferences.setSetupShortcut(combo, for: id)
        applyHotKeyRegistrations()
    }

    public func applySetup(id: UUID) {
        guard !isScreenLocked,
              let setup = preferences.setups.first(where: { $0.id == id })
        else {
            return
        }

        if preferences.preferences.isPaused {
            preferences.preferences.isPaused = false
        }

        pendingSetupCleanupTask?.cancel()
        pendingSetupCleanupTask = nil
        pendingSetupTargets.removeAll()
        pendingSetupExpiry = nil
        pinnedDisplayOverrides.removeAll()

        permissionManager.refresh()
        guard permissionManager.isTrusted else {
            for dispSnapshot in setup.displays {
                if let live = displays.first(where: { $0.id == dispSnapshot.displayID })
                    ?? displays.first(where: { $0.name == dispSnapshot.displayName })
                {
                    preferences.setLayoutMode(dispSnapshot.layoutMode, for: live.id)
                    preferences.setDisplayEnabled(dispSnapshot.isEnabled, for: live.id)
                    preferences.setMaxTiles(dispSnapshot.maxTiles, for: live.id)
                    preferences.setSplitWeights(dispSnapshot.splitWeights, for: live.id)
                }
            }
            lastAppliedSetupID = setup.id
            flashSetupStatus("已应用「\(setup.name)」的屏幕配置（授权辅助功能后可自动排窗）")
            return
        }

        let snapshot = enumerator.captureSnapshot(knownMinSizes: preferences.minSizeCache)
        updateDisplaysAndFocusMetadata(from: snapshot)

        let descriptors = snapshot.displays.map {
            SetupDisplayDescriptor(
                id: $0.id,
                name: $0.name,
                isPrimary: $0.isPrimary,
                isBuiltIn: $0.isBuiltIn,
                formFactor: $0.formFactor
            )
        }
        let tileableWindows = snapshot.windows.filter { window in
            RuleEngine.classify(
                window,
                userRules: preferences.preferences.floatRules,
                tempFloatingIDs: workspaceState.tempFloatingIDs
            ).isTileable
        }

        let plan = SetupMatcher.buildRestorePlan(
            setup: setup,
            currentDisplays: descriptors,
            openWindows: tileableWindows
        )

        let pinDeadline = Date().addingTimeInterval(0.9)
        for (windowID, targetDisplayID) in plan.windowDisplayMoves {
            pinnedDisplayOverrides[windowID] = (targetDisplayID, pinDeadline)
        }

        for (displayID, dispSnapshot) in plan.displayMappings {
            preferences.setLayoutMode(dispSnapshot.layoutMode, for: displayID)
            preferences.setDisplayEnabled(dispSnapshot.isEnabled, for: displayID)
            preferences.setMaxTiles(dispSnapshot.maxTiles, for: displayID)
            preferences.setSplitWeights(dispSnapshot.splitWeights, for: displayID)

            workspaceState.setLayout(dispSnapshot.layoutMode, for: displayID)
            workspaceState.setMaxTiles(dispSnapshot.maxTiles, for: displayID)
            workspaceState.setSplitWeights(dispSnapshot.splitWeights, for: displayID)

            if dispSnapshot.isEnabled, !dispSnapshot.layoutMode.isFreeMode {
                let slots = plan.resolvedSlotsByDisplay[displayID] ?? []
                workspaceState.applySetupSlots(slots, for: displayID)
            }
        }

        // Gently place any unlisted open windows trailing behind setup slots (never displacing Slot 0).
        var gentleConfig = preferences.preferences.tilingConfig
        gentleConfig.newWindowPlacement = .lastTile
        let allLiveSet = snapshot.allLiveWindowIDs.isEmpty
            ? Set(snapshot.windows.map(\.id))
            : snapshot.allLiveWindowIDs
        let allOnScreenSet = Set(snapshot.windows.map(\.id))

        for (displayID, dispSnapshot) in plan.displayMappings
        where dispSnapshot.isEnabled && !dispSnapshot.layoutMode.isFreeMode
        {
            let targetIDs = tileableWindows
                .filter { (plan.windowDisplayMoves[$0.id] ?? $0.displayID) == displayID }
                .map(\.id)
            workspaceState.reconcile(
                tileableWindowIDs: targetIDs,
                for: displayID,
                config: gentleConfig,
                allLiveWindowIDs: allLiveSet,
                onScreenWindowIDs: allOnScreenSet
            )
        }

        performLayoutPass(snapshot: snapshot, allowMinSizeRetry: true)
        lastAppliedSetupID = setup.id

        if setup.launchMissingApps && !plan.missingBundleIDsToLaunch.isEmpty {
            pendingSetupTargets = plan.pendingTargets
            pendingSetupExpiry = Date().addingTimeInterval(6.0)
            launchMissingApps(bundleIDs: plan.missingBundleIDsToLaunch)
            pendingSetupCleanupTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(6.2))
                guard !Task.isCancelled, let self else { return }
                self.pendingSetupTargets.removeAll()
                self.pendingSetupExpiry = nil
            }
            flashSetupStatus("已应用「\(setup.name)」，正在启动 \(plan.missingBundleIDsToLaunch.count) 个缺失应用…")
        } else {
            flashSetupStatus("已应用「\(setup.name)」")
        }
    }

    private func captureDisplaySnapshots() -> [SetupDisplaySnapshot] {
        let snapshot = permissionManager.isTrusted
            ? enumerator.captureSnapshot(knownMinSizes: preferences.minSizeCache)
            : nil
        if let snapshot {
            updateDisplaysAndFocusMetadata(from: snapshot)
        }

        let sourceDisplays = snapshot?.displays ?? displays
        let windowMap = snapshot.map { Dictionary(uniqueKeysWithValues: $0.windows.map { ($0.id, $0) }) }
            ?? lastWindowLookup

        return sourceDisplays.map { display in
            let mode = preferences.layoutMode(for: display.id)
            let isEnabled = preferences.isDisplayEnabled(display.id)
            let maxTiles = maxTiles(for: display.id)
            let weights = preferences.splitWeights(for: display.id)

            var slots: [SetupTileSlot] = []
            if isEnabled && !mode.isFreeMode {
                let ws = workspaceState.workspace(for: display.id)
                for tileSlot in ws.tiles {
                    var matchers: [SetupWindowMatcher] = []
                    var resolvedActiveIndex = 0
                    for winID in tileSlot.windowIDs {
                        guard let win = windowMap[winID],
                              let bundleID = win.bundleID,
                              !bundleID.isEmpty
                        else {
                            continue
                        }
                        if winID == tileSlot.activeWindowID {
                            resolvedActiveIndex = matchers.count
                        }
                        matchers.append(
                            SetupWindowMatcher(
                                bundleID: bundleID,
                                appName: win.appName,
                                titleHint: win.title
                            )
                        )
                    }
                    if !matchers.isEmpty {
                        slots.append(
                            SetupTileSlot(
                                windows: matchers,
                                activeIndex: resolvedActiveIndex,
                                isManuallyStacked: tileSlot.isManuallyStacked && matchers.count > 1
                            )
                        )
                    }
                }
            }

            return SetupDisplaySnapshot(
                displayID: display.id,
                displayName: display.name,
                isPrimary: display.isPrimary,
                isBuiltIn: display.isBuiltIn,
                formFactor: display.formFactor,
                layoutMode: mode,
                isEnabled: isEnabled,
                maxTiles: maxTiles,
                splitWeights: weights,
                slots: slots
            )
        }
    }

    private func launchMissingApps(bundleIDs: [String]) {
        for bundleID in bundleIDs {
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                continue
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in }
        }
    }

    private func flashSetupStatus(_ message: String) {
        setupStatusClearTask?.cancel()
        setupStatusMessage = message
        setupStatusClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled, let self else { return }
            self.setupStatusMessage = nil
        }
    }

    public func setBorderEnabled(_ enabled: Bool) {
        preferences.preferences.borderEnabled = enabled
        refreshFocusAndBorder()
    }

    public func setStackHoverBarEnabled(_ enabled: Bool) {
        preferences.preferences.stackHoverBarEnabled = enabled
        refreshFocusAndBorder()
    }

    public func refreshBorderAppearance() {
        refreshFocusAndBorder()
    }

    // MARK: - Overview Panel & Stacked Window Actions

    public func toggleOverview() {
        if isOverviewVisible {
            closeOverview()
        } else {
            openOverview()
        }
    }

    public func openOverview() {
        permissionManager.refresh()
        guard permissionManager.isTrusted else { return }

        let snapshot = enumerator.captureSnapshot(knownMinSizes: preferences.minSizeCache)
        updateDisplaysAndFocusMetadata(from: snapshot)
        overviewSnapshot = buildOverviewSnapshot(from: snapshot)
        isOverviewVisible = true
        borderTargetRect = nil
        stackedTileOverlays = []
    }

    public func closeOverview() {
        guard isOverviewVisible else { return }
        isOverviewVisible = false
        overviewSnapshot = nil
        refreshFocusAndBorder()
    }

    public func refreshOverviewSnapshot() {
        guard permissionManager.isTrusted else { return }
        let snapshot = enumerator.captureSnapshot(knownMinSizes: preferences.minSizeCache)
        updateDisplaysAndFocusMetadata(from: snapshot)
        overviewSnapshot = buildOverviewSnapshot(from: snapshot)
    }

    public func activateWindow(
        _ windowID: WindowID,
        on displayID: DisplayID,
        closeOverviewIfOpen: Bool = false
    ) {
        if closeOverviewIfOpen && isOverviewVisible {
            isOverviewVisible = false
            overviewSnapshot = nil
        }
        focusWindow(id: windowID, on: displayID)
    }

    public func unstackWindow(
        _ windowID: WindowID,
        on displayID: DisplayID,
        refreshOverview: Bool = false
    ) {
        guard permissionManager.isTrusted, !preferences.preferences.isPaused else { return }
        if workspaceState.unstackWindow(windowID, on: displayID) {
            retileAll()
            if refreshOverview && isOverviewVisible {
                refreshOverviewSnapshot()
            } else {
                focusWindow(id: windowID, on: displayID)
            }
        }
    }

    public func moveWindowBetweenTiles(
        windowID: WindowID,
        fromDisplay: DisplayID,
        toDisplay: DisplayID,
        targetSlot: Int?,
        swap: Bool,
        refreshOverview: Bool = false
    ) {
        guard permissionManager.isTrusted, !preferences.preferences.isPaused else { return }

        if fromDisplay == toDisplay {
            if let targetSlot {
                if workspaceState.slotIndex(containing: windowID, on: fromDisplay) == targetSlot {
                    workspaceState.activateWindow(windowID, on: fromDisplay)
                } else if swap {
                    workspaceState.swapWindow(windowID, withTile: targetSlot, on: fromDisplay)
                } else {
                    workspaceState.stackWindow(windowID, ontoTile: targetSlot, on: fromDisplay)
                }
                retileAll()
            } else {
                _ = workspaceState.unstackWindow(windowID, on: fromDisplay)
                retileAll()
            }
        } else if let targetDisplay = displays.first(where: { $0.id == toDisplay }) {
            let preserveOverview = refreshOverview && isOverviewVisible
            if !preferences.isDisplayEnabled(targetDisplay.id) {
                workspaceState.removeWindow(windowID, from: fromDisplay)
                moveAXWindowOntoDisplay(windowID: windowID, targetDisplay: targetDisplay)
                retileAll()
            } else if swap,
                      let targetSlot,
                      let sourceDisplay = displays.first(where: { $0.id == fromDisplay }),
                      let swappedTargetID = workspaceState.swapWindowsAcrossDisplays(
                          sourceWindowID: windowID,
                          sourceDisplay: fromDisplay,
                          targetDisplay: targetDisplay.id,
                          targetSlot: targetSlot
                      )
            {
                moveAXWindowOntoDisplay(windowID: windowID, targetDisplay: targetDisplay)
                moveAXWindowOntoDisplay(windowID: swappedTargetID, targetDisplay: sourceDisplay)
                retileAll()
            } else {
                moveWindowPhysicallyAndRetile(
                    windowID: windowID,
                    from: fromDisplay,
                    to: targetDisplay,
                    targetSlot: targetSlot,
                    stack: targetSlot != nil,
                    shouldFocus: !preserveOverview
                )
            }
        }

        if refreshOverview && isOverviewVisible {
            refreshOverviewSnapshot()
        } else {
            focusWindow(id: windowID, on: toDisplay)
        }
    }

    public func beginCardDrag(windowID: WindowID, sourceDisplayID: DisplayID, sourceSlotIndex: Int) {
        guard permissionManager.isTrusted, !preferences.preferences.isPaused else { return }
        observer.isInteractionPaused = true
        settleRecheckTask?.cancel()
        cardDragSession = CardDragSession(
            windowID: windowID,
            sourceDisplayID: sourceDisplayID,
            sourceSlotIndex: sourceSlotIndex,
            pendingDropTarget: nil
        )
    }

    public func updateCardDrag(at pointAX: Point, modifiers: NSEvent.ModifierFlags) {
        guard var session = cardDragSession else { return }
        let target = resolveDropTarget(
            at: pointAX,
            modifiers: modifiers,
            sourceDisplayID: session.sourceDisplayID,
            sourceSlotIndex: session.sourceSlotIndex,
            snapshot: lastSnapshot
        )
        session.pendingDropTarget = target
        cardDragSession = session
        applyDropHighlight(target, primaryHeight: lastSnapshot?.primaryHeight ?? 0)
    }

    public func finishCardDrag(at pointAX: Point, modifiers: NSEvent.ModifierFlags) {
        observer.isInteractionPaused = false
        let finished = cardDragSession
        cardDragSession = nil
        dropHighlight = nil

        guard let session = finished else { return }
        let target = resolveDropTarget(
            at: pointAX,
            modifiers: modifiers,
            sourceDisplayID: session.sourceDisplayID,
            sourceSlotIndex: session.sourceSlotIndex,
            snapshot: lastSnapshot
        ) ?? session.pendingDropTarget

        guard let target else {
            refreshFocusAndBorder()
            return
        }

        applyResolvedDrop(
            windowID: session.windowID,
            fromDisplay: session.sourceDisplayID,
            target: target,
            windowAlreadyMovedPhysically: false
        )
    }

    private func applyResolvedDrop(
        windowID: WindowID,
        fromDisplay: DisplayID,
        target: DropTarget,
        windowAlreadyMovedPhysically: Bool
    ) {
        if target.kind == .splitNewTile {
            _ = workspaceState.unstackWindow(windowID, on: target.displayID, insertAt: target.targetSlot)
            retileAll()
            focusWindow(id: windowID, on: target.displayID)
            return
        }

        if target.displayID == fromDisplay {
            if let targetSlot = target.targetSlot {
                if workspaceState.slotIndex(containing: windowID, on: target.displayID) == targetSlot {
                    workspaceState.activateWindow(windowID, on: target.displayID)
                } else if target.kind == .swap {
                    workspaceState.swapWindow(windowID, withTile: targetSlot, on: target.displayID)
                } else {
                    workspaceState.stackWindow(windowID, ontoTile: targetSlot, on: target.displayID)
                }
            }
            retileAll()
            focusWindow(id: windowID, on: target.displayID)
            return
        }

        guard let targetDisplay = displays.first(where: { $0.id == target.displayID }) else {
            retileAll()
            return
        }

        if !preferences.isDisplayEnabled(targetDisplay.id) {
            workspaceState.removeWindow(windowID, from: fromDisplay)
            if !windowAlreadyMovedPhysically {
                moveAXWindowOntoDisplay(windowID: windowID, targetDisplay: targetDisplay)
            }
            retileAll()
            focusWindow(id: windowID, on: targetDisplay.id)
            return
        }

        if target.kind == .swap,
           let targetSlot = target.targetSlot,
           let sourceDisplay = displays.first(where: { $0.id == fromDisplay }),
           let swappedTargetID = workspaceState.swapWindowsAcrossDisplays(
               sourceWindowID: windowID,
               sourceDisplay: fromDisplay,
               targetDisplay: targetDisplay.id,
               targetSlot: targetSlot
           )
        {
            moveAXWindowOntoDisplay(windowID: windowID, targetDisplay: targetDisplay)
            moveAXWindowOntoDisplay(windowID: swappedTargetID, targetDisplay: sourceDisplay)
            retileAll()
            focusWindow(id: windowID, on: targetDisplay.id)
        } else {
            moveWindowPhysicallyAndRetile(
                windowID: windowID,
                from: fromDisplay,
                to: targetDisplay,
                targetSlot: target.targetSlot,
                stack: target.kind == .stack
            )
            focusWindow(id: windowID, on: targetDisplay.id)
        }
    }

    public func cancelCardDrag() {
        observer.isInteractionPaused = false
        cardDragSession = nil
        dropHighlight = nil
        refreshFocusAndBorder()
    }

    public func focusDirection(_ direction: Direction) {
        guard permissionManager.isTrusted,
              !preferences.preferences.isPaused,
              let focused = focusedWindow,
              let result = lastResultsByDisplay[focused.displayID],
              let currentSlot = workspaceState.slotIndex(containing: focused.id, on: focused.displayID),
              let neighborSlot = LayoutEngine.neighborTileIndex(
                  from: currentSlot,
                  direction: direction,
                  tileFrames: result.tileFrames
              )
        else {
            return
        }

        let ws = workspaceState.workspace(for: focused.displayID)
        guard ws.tiles.indices.contains(neighborSlot) else { return }
        let targetID = ws.tiles[neighborSlot].activeWindowID
        focusWindow(id: targetID, on: focused.displayID)
    }

    public func swapDirection(_ direction: Direction) {
        guard permissionManager.isTrusted,
              !preferences.preferences.isPaused,
              let focused = focusedWindow,
              let result = lastResultsByDisplay[focused.displayID],
              let currentSlot = workspaceState.slotIndex(containing: focused.id, on: focused.displayID),
              let neighborSlot = LayoutEngine.neighborTileIndex(
                  from: currentSlot,
                  direction: direction,
                  tileFrames: result.tileFrames
              )
        else {
            return
        }

        workspaceState.swapWindow(focused.id, withTile: neighborSlot, on: focused.displayID)
        retileAll()
    }

    public func promoteFocusedToMain() {
        guard permissionManager.isTrusted,
              !preferences.preferences.isPaused,
              let focused = focusedWindow
        else {
            return
        }
        workspaceState.promoteToMain(focused.id, on: focused.displayID)
        retileAll()
    }

    public func toggleZoomFocused() {
        guard permissionManager.isTrusted,
              !preferences.preferences.isPaused,
              let focused = focusedWindow
        else {
            return
        }
        workspaceState.toggleZoom(focused.id, on: focused.displayID)
        retileAll()
    }

    public func cycleFocusedStack(delta: Int) {
        guard permissionManager.isTrusted,
              !preferences.preferences.isPaused,
              let focused = focusedWindow,
              let nextID = workspaceState.cycleStack(for: focused.id, delta: delta, on: focused.displayID)
        else {
            return
        }
        focusWindow(id: nextID, on: focused.displayID)
    }

    public func activateStackedWindow(_ windowID: WindowID) {
        guard let displayID = activeDisplayID else { return }
        workspaceState.activateWindow(windowID, on: displayID)
        focusWindow(id: windowID, on: displayID)
    }

    public func unstackFocusedWindow() {
        guard permissionManager.isTrusted,
              !preferences.preferences.isPaused,
              let focused = focusedWindow
        else {
            return
        }
        if workspaceState.unstackWindow(focused.id, on: focused.displayID) {
            retileAll()
            focusWindow(id: focused.id, on: focused.displayID)
        }
    }

    public func moveFocusedToNextScreen() {
        let enabledDisplays = displays.filter { preferences.isDisplayEnabled($0.id) }
        guard permissionManager.isTrusted,
              !preferences.preferences.isPaused,
              enabledDisplays.count > 1,
              let focused = focusedWindow,
              let currentIndex = enabledDisplays.firstIndex(where: { $0.id == focused.displayID })
        else {
            return
        }

        let nextDisplay = enabledDisplays[(currentIndex + 1) % enabledDisplays.count]
        moveWindowPhysicallyAndRetile(
            windowID: focused.id,
            from: focused.displayID,
            to: nextDisplay,
            targetSlot: nil,
            stack: false
        )
    }

    public func retileAll(recenterFloats: Bool = false) {
        guard !isScreenLocked else { return }
        if recenterFloats {
            centeredFloatPositionedIDs.removeAll()
        }
        refreshStageManagerStatus()
        permissionManager.refresh()
        guard permissionManager.isTrusted else {
            let (currentDisplays, _) = DisplayGeometry.currentDisplays()
            displays = currentDisplays
            activeDisplayID = currentDisplays.first(where: \.isPrimary)?.id ?? currentDisplays.first?.id
            borderTargetRect = nil
            focusedStackBadge = nil
            focusedStackWindows = []
            stackedTileOverlays = []
            lastOverflowWindowNames = []
            return
        }

        observer.syncObserversWithRunningApps()

        let snapshot = enumerator.captureSnapshot(knownMinSizes: preferences.minSizeCache)
        updateDisplaysAndFocusMetadata(from: snapshot)

        if preferences.preferences.isPaused {
            lastOverflowWindowNames = []
            borderTargetRect = nil
            focusedStackBadge = nil
            focusedStackWindows = []
            stackedTileOverlays = []
            return
        }

        performLayoutPass(snapshot: snapshot, allowMinSizeRetry: true)
    }

    public func refreshFocusAndBorder() {
        guard !isScreenLocked else { return }
        refreshStageManagerStatus()
        guard permissionManager.isTrusted else {
            borderTargetRect = nil
            focusedStackBadge = nil
            focusedStackWindows = []
            stackedTileOverlays = []
            return
        }

        let snapshot = enumerator.captureSnapshot(knownMinSizes: preferences.minSizeCache)
        updateDisplaysAndFocusMetadata(from: snapshot)

        if !preferences.preferences.isPaused,
           let focused = focusedWindow,
           preferences.isDisplayEnabled(focused.displayID),
           RuleEngine.classify(
               focused,
               userRules: preferences.preferences.floatRules,
               tempFloatingIDs: workspaceState.tempFloatingIDs
           ).isTileable,
           !workspaceState.workspace(for: focused.displayID).allManagedWindowIDs.contains(focused.id)
        {
            performLayoutPass(snapshot: snapshot, allowMinSizeRetry: true)
            return
        }

        if let focused = focusedWindow,
           workspaceState.slotIndex(containing: focused.id, on: focused.displayID) != nil
        {
            workspaceState.activateWindow(focused.id, on: focused.displayID)
        }

        updateBorderTarget(from: snapshot, appliedFrames: [:])
    }

    public func runningRegularApps() -> [(bundleID: String, appName: String)] {
        let selfBundle = RuleEngine.selfBundleID
        var seen: Set<String> = []
        var result: [(bundleID: String, appName: String)] = []

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bundleID = app.bundleIdentifier,
                  bundleID != selfBundle,
                  !seen.contains(bundleID)
            else {
                continue
            }
            seen.insert(bundleID)
            result.append((bundleID: bundleID, appName: app.localizedName ?? bundleID))
        }

        return result.sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }

    private func startIfReady() {
        refreshStageManagerStatus()
        permissionManager.refresh()
        let (currentDisplays, _) = DisplayGeometry.currentDisplays()
        displays = currentDisplays
        if activeDisplayID == nil {
            activeDisplayID = currentDisplays.first(where: \.isPrimary)?.id ?? currentDisplays.first?.id
        }

        guard permissionManager.isTrusted else { return }
        observer.start()
        mouseMonitor.start()
        retileAll()
    }

    private func handleSystemEvent(_ event: SystemEvent) {
        switch event {
        case .screenLocked:
            handleScreenLocked()
            return
        case .screenUnlocked:
            handleScreenUnlocked()
            return
        default:
            break
        }

        guard !isScreenLocked, dragSession == nil, cardDragSession == nil else { return }
        switch event {
        case .focusChanged:
            refreshFocusAndBorder()
        case .borderRefreshOnly:
            refreshBorderFrameOnly()
        case .spaceChanged:
            handleSpaceChanged()
        case .windowsChanged, .screensChanged, .appTerminated:
            retileAll()
        case .screenLocked, .screenUnlocked:
            break
        }
    }

    private func handleScreenLocked() {
        isScreenLocked = true
        settleRecheckTask?.cancel()
        settleRecheckTask = nil
        spaceChangeCooldownTask?.cancel()
        spaceChangeCooldownTask = nil
        unlockCooldownTask?.cancel()
        unlockCooldownTask = nil
        titleGraceTask?.cancel()
        titleGraceTask = nil
        pendingSetupCleanupTask?.cancel()
        pendingSetupCleanupTask = nil
        setupStatusClearTask?.cancel()
        setupStatusClearTask = nil
        if dragSession != nil {
            liveFramePusher.endSessionAndWait()
        }
        dragSession = nil
        cardDragSession = nil
        pendingSetupTargets.removeAll()
        pendingSetupExpiry = nil
        pinnedDisplayOverrides.removeAll()
        setupStatusMessage = nil
        isDragging = false
        observer.isInteractionPaused = false
        borderTargetRect = nil
        focusedStackBadge = nil
        focusedStackWindows = []
        stackedTileOverlays = []
        dropHighlight = nil
        closeOverview()
    }

    private func handleScreenUnlocked() {
        unlockCooldownTask?.cancel()
        unlockCooldownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self else { return }
            self.isScreenLocked = false
            self.refreshStageManagerStatus()
            self.retileAll()
        }
    }

    private func handleSpaceChanged() {
        settleRecheckTask?.cancel()
        spaceChangeCooldownTask?.cancel()
        borderTargetRect = nil
        stackedTileOverlays = []
        closeOverview()
        spaceChangeCooldownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, let self, self.dragSession == nil, self.cardDragSession == nil else { return }
            self.retileAll()
        }
    }

    private func refreshBorderFrameOnly() {
        guard permissionManager.isTrusted,
              !preferences.preferences.isPaused,
              !isDragging,
              let snapshot = lastSnapshot
        else {
            return
        }
        updateBorderTarget(from: snapshot, appliedFrames: [:])
    }

    private func handleHotKey(_ action: HotKeyAction) {
        switch action {
        case .layoutGrid: setLayoutMode(.grid)
        case .layoutColumns: setLayoutMode(.columns)
        case .layoutRows: setLayoutMode(.rows)
        case .layoutSide: setLayoutMode(.side)
        case .focusLeft: focusDirection(.left)
        case .focusRight: focusDirection(.right)
        case .focusUp: focusDirection(.up)
        case .focusDown: focusDirection(.down)
        case .swapLeft: swapDirection(.left)
        case .swapRight: swapDirection(.right)
        case .swapUp: swapDirection(.up)
        case .swapDown: swapDirection(.down)
        case .promoteToMain: promoteFocusedToMain()
        case .toggleZoom: toggleZoomFocused()
        case .stackPrev: cycleFocusedStack(delta: -1)
        case .stackNext: cycleFocusedStack(delta: 1)
        case .moveToNextScreen: moveFocusedToNextScreen()
        case .retile: retileAll(recenterFloats: true)
        case .toggleFloatWindow: toggleTempFloatFocusedWindow()
        case .togglePause: togglePause()
        case .toggleOverview: toggleOverview()
        }
    }

    private func handleCustomHotKey(_ storageKey: String) {
        guard let setup = preferences.setups.first(where: { $0.shortcutStorageKey == storageKey }) else {
            return
        }
        applySetup(id: setup.id)
    }

    // MARK: - Mouse Drag & Edge Resize State Machine

    private func handleMouseDown(at pointAX: Point) {
        settleRecheckTask?.cancel()
        if dragSession != nil {
            liveFramePusher.endSessionAndWait()
        }
        dragSession = nil
        dropHighlight = nil

        guard permissionManager.isTrusted, !preferences.preferences.isPaused else { return }

        let snapshot = enumerator.captureSnapshot(knownMinSizes: preferences.minSizeCache)
        lastSnapshot = snapshot
        lastWindowLookup = Dictionary(uniqueKeysWithValues: snapshot.windows.map { ($0.id, $0) })

        for window in snapshot.windows {
            guard !window.isMinimized,
                  window.role == "AXWindow",
                  window.subrole == nil || window.subrole == "AXStandardWindow"
            else {
                continue
            }
            let hitRect = window.frame.insetBy(dx: -5, dy: -5)
            guard hitRect.contains(pointAX) else { continue }

            // Floating-rule, temporary-floating, and non-tileable windows move freely without drop highlights.
            guard RuleEngine.classify(
                window,
                userRules: preferences.preferences.floatRules,
                tempFloatingIDs: workspaceState.tempFloatingIDs
            ).isTileable else {
                return
            }

            let slotIdx: Int?
            let isOverflowFloat: Bool
            if preferences.isDisplayEnabled(window.displayID) {
                let ws = workspaceState.workspace(for: window.displayID)
                if ws.floatingOverflowIDs.contains(window.id) {
                    slotIdx = nil
                    isOverflowFloat = true
                } else {
                    guard let resolvedSlot = workspaceState.slotIndex(containing: window.id, on: window.displayID) else {
                        return
                    }
                    if ws.zoomedWindowID == window.id {
                        return
                    }
                    slotIdx = resolvedSlot
                    isOverflowFloat = false
                }
            } else {
                slotIdx = nil
                isOverflowFloat = false
            }

            let resizeEdge = (slotIdx != nil) && Self.isPointOnResizeEdge(pointAX, frame: window.frame)
            observer.isInteractionPaused = true
            dragSession = DragSession(
                windowID: window.id,
                displayID: window.displayID,
                slotIndex: slotIdx,
                isResizeEdgeHit: resizeEdge,
                isOverflowFloat: isOverflowFloat,
                initialFrame: window.frame,
                kind: .undecided,
                lastSampleTime: .distantPast,
                pendingDropTarget: nil,
                pendingSplitWeights: nil
            )
            return
        }
    }

    private static func isPointOnResizeEdge(_ point: Point, frame: Rect) -> Bool {
        let nearLeft = abs(point.x - frame.minX) <= 10.0
        let nearRight = abs(point.x - frame.maxX) <= 10.0
        let nearBottom = abs(point.y - frame.maxY) <= 10.0
        let nearTop = abs(point.y - frame.minY) <= 6.0
        return nearLeft || nearRight || nearBottom || nearTop
    }

    private func handleMouseDragged(at pointAX: Point, modifiers: NSEvent.ModifierFlags) {
        guard var session = dragSession else { return }
        let now = Date()
        let minInterval: TimeInterval = (session.kind == .resizing) ? 0.008 : 0.020
        guard now.timeIntervalSince(session.lastSampleTime) >= minInterval else { return }
        session.lastSampleTime = now

        guard let snapshot = lastSnapshot else {
            dragSession = session
            return
        }

        if session.kind == .undecided {
            guard let axEl = snapshot.elements[session.windowID],
                  let currentFrame = accessibilityClient.frame(of: axEl)
            else {
                dragSession = session
                return
            }

            let sizeChanged = abs(currentFrame.width - session.initialFrame.width) > 1.5
                || abs(currentFrame.height - session.initialFrame.height) > 1.5
            let posMoved = abs(currentFrame.x - session.initialFrame.x) > 10.0
                || abs(currentFrame.y - session.initialFrame.y) > 10.0

            if session.isResizeEdgeHit && sizeChanged && session.slotIndex != nil {
                let edges = SplitResizer.detectResizedEdges(
                    oldFrame: session.initialFrame,
                    newFrame: currentFrame,
                    threshold: 1.0
                )
                if !edges.isEmpty {
                    session.kind = .resizing
                    session.activeResizeEdges = edges
                    session.resizeAnchorMouseAX = pointAX
                    session.resizeAnchorFrame = currentFrame
                    isDragging = true
                    liveFramePusher.beginSession()
                }
            } else if posMoved {
                session.kind = .moving
                isDragging = true
            }
        }

        switch session.kind {
        case .resizing:
            let liveFrame: Rect
            if let anchorMouse = session.resizeAnchorMouseAX,
               let anchorFrame = session.resizeAnchorFrame,
               !session.activeResizeEdges.isEmpty
            {
                liveFrame = SplitResizer.projectedFrame(
                    anchorFrame: anchorFrame,
                    edges: session.activeResizeEdges,
                    deltaX: pointAX.x - anchorMouse.x,
                    deltaY: pointAX.y - anchorMouse.y
                )
            } else if let axEl = snapshot.elements[session.windowID],
                      let queried = accessibilityClient.frame(of: axEl)
            {
                liveFrame = queried
            } else {
                dragSession = session
                return
            }

            if let newWeights = computeAndPreviewSplitResize(
                session: &session,
                liveFrame: liveFrame,
                snapshot: snapshot
            ) {
                session.pendingSplitWeights = newWeights
            }
            dropHighlight = nil

        case .moving:
            let target = resolveDropTarget(
                at: pointAX,
                modifiers: modifiers,
                sourceDisplayID: session.displayID,
                sourceSlotIndex: session.slotIndex,
                isOverflowFloat: session.isOverflowFloat,
                snapshot: snapshot
            )
            session.pendingDropTarget = target
            applyDropHighlight(target, primaryHeight: snapshot.primaryHeight)

        case .undecided:
            break
        }

        dragSession = session
    }

    private func handleMouseUp(at pointAX: Point, modifiers: NSEvent.ModifierFlags) {
        observer.isInteractionPaused = false
        let finishedSession = dragSession
        dragSession = nil
        isDragging = false
        dropHighlight = nil

        guard let session = finishedSession else { return }

        switch session.kind {
        case .resizing:
            liveFramePusher.endSessionAndWait()
            if let snapshot = lastSnapshot,
               let axEl = snapshot.elements[session.windowID],
               let finalFrame = accessibilityClient.frame(of: axEl),
               let finalWeights = computeFinalSplitWeights(
                   session: session,
                   finalFrame: finalFrame,
                   snapshot: snapshot
               ) ?? session.pendingSplitWeights
            {
                preferences.setSplitWeights(finalWeights, for: session.displayID)
                workspaceState.setSplitWeights(finalWeights, for: session.displayID)
            } else if let pending = session.pendingSplitWeights {
                preferences.setSplitWeights(pending, for: session.displayID)
                workspaceState.setSplitWeights(pending, for: session.displayID)
            }
            retileAll()

        case .moving:
            let target = resolveDropTarget(
                at: pointAX,
                modifiers: modifiers,
                sourceDisplayID: session.displayID,
                sourceSlotIndex: session.slotIndex,
                isOverflowFloat: session.isOverflowFloat,
                snapshot: lastSnapshot
            ) ?? session.pendingDropTarget
            guard let target else {
                if !session.isOverflowFloat && preferences.isDisplayEnabled(session.displayID) {
                    retileAll()
                } else {
                    refreshFocusAndBorder()
                }
                return
            }

            // Allow native macOS tab re-attachment to settle before stacking same-PID windows dropped on tab bar.
            if target.displayID == session.displayID,
               target.kind == .stack,
               let targetSlot = target.targetSlot,
               let draggedWin = lastWindowLookup[session.windowID],
               case let ws = workspaceState.workspace(for: target.displayID),
               ws.tiles.indices.contains(targetSlot),
               let targetActiveWin = lastWindowLookup[ws.tiles[targetSlot].activeWindowID],
               targetActiveWin.pid == draggedWin.pid,
               pointAX.y <= target.axRect.minY + 64.0
            {
                let winID = session.windowID
                let displayID = target.displayID
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(160))
                    guard let self, self.dragSession == nil, self.cardDragSession == nil else { return }
                    let freshSnapshot = self.enumerator.captureSnapshot(knownMinSizes: self.preferences.minSizeCache)
                    if freshSnapshot.allLiveWindowIDs.contains(winID) {
                        self.workspaceState.stackWindow(winID, ontoTile: targetSlot, on: displayID)
                        self.retileAll()
                        self.focusWindow(id: winID, on: displayID)
                    } else {
                        self.retileAll()
                    }
                }
                return
            }

            applyResolvedDrop(
                windowID: session.windowID,
                fromDisplay: session.displayID,
                target: target,
                windowAlreadyMovedPhysically: true
            )

        case .undecided:
            refreshFocusAndBorder()
        }
    }

    private func handleFlagsChanged(_ modifiers: NSEvent.ModifierFlags) {
        let (_, primaryHeight) = DisplayGeometry.currentDisplays()
        let appKitLoc = NSEvent.mouseLocation
        let pointAX = Point(
            x: Double(appKitLoc.x),
            y: primaryHeight > 0 ? (primaryHeight - Double(appKitLoc.y)) : Double(appKitLoc.y)
        )

        if cardDragSession != nil {
            updateCardDrag(at: pointAX, modifiers: modifiers)
            return
        }

        guard var session = dragSession, session.kind == .moving, let snapshot = lastSnapshot else { return }
        let target = resolveDropTarget(
            at: pointAX,
            modifiers: modifiers,
            sourceDisplayID: session.displayID,
            sourceSlotIndex: session.slotIndex,
            isOverflowFloat: session.isOverflowFloat,
            snapshot: snapshot
        )
        session.pendingDropTarget = target
        dragSession = session
        applyDropHighlight(target, primaryHeight: snapshot.primaryHeight)
    }

    private func applyDropHighlight(_ target: DropTarget?, primaryHeight: Double) {
        let nextState: DropHighlightState? = {
            guard let target else { return nil }
            let referenceHeight = primaryHeight > 0 ? primaryHeight : DisplayGeometry.currentDisplays().primaryHeight
            let appKitRect = DisplayGeometry.axToAppKit(target.axRect, primaryHeight: referenceHeight)
            return DropHighlightState(
                frameAppKit: Rect(
                    x: Double(appKitRect.origin.x),
                    y: Double(appKitRect.origin.y),
                    width: Double(appKitRect.size.width),
                    height: Double(appKitRect.size.height)
                ),
                caption: target.caption,
                kind: target.kind
            )
        }()
        if dropHighlight != nextState {
            dropHighlight = nextState
        }
    }

    private func computeFinalSplitWeights(
        session: DragSession,
        finalFrame: Rect,
        snapshot: WindowSnapshot
    ) -> SplitWeights? {
        guard let slotIndex = session.slotIndex,
              let display = snapshot.displays.first(where: { $0.id == session.displayID }),
              let prevResult = lastResultsByDisplay[session.displayID]
        else {
            return nil
        }

        let config = preferences.preferences.tilingConfig
        let padding = max(0, config.outerPadding)
        let inner = display.visibleFrame.insetBy(dx: padding, dy: padding)
        let ws = workspaceState.workspace(for: session.displayID)

        return SplitResizer.applyResize(
            workspace: ws,
            tileFrames: prevResult.tileFrames,
            resizedSlotIndex: slotIndex,
            oldFrame: session.initialFrame,
            newFrame: finalFrame,
            innerBounds: inner,
            gap: max(0, config.windowGap),
            edgeThreshold: 1.0
        )
    }

    private func computeAndPreviewSplitResize(
        session: inout DragSession,
        liveFrame: Rect,
        snapshot: WindowSnapshot
    ) -> SplitWeights? {
        guard let slotIndex = session.slotIndex,
              let display = snapshot.displays.first(where: { $0.id == session.displayID }),
              let prevResult = lastResultsByDisplay[session.displayID]
        else {
            return nil
        }

        let config = preferences.preferences.tilingConfig
        let padding = max(0, config.outerPadding)
        let inner = display.visibleFrame.insetBy(dx: padding, dy: padding)
        let ws = workspaceState.workspace(for: session.displayID)

        guard let newWeights = SplitResizer.applyResize(
            workspace: ws,
            tileFrames: prevResult.tileFrames,
            resizedSlotIndex: slotIndex,
            oldFrame: session.initialFrame,
            newFrame: liveFrame,
            innerBounds: inner,
            gap: max(0, config.windowGap),
            edgeThreshold: 1.0
        ) else {
            return nil
        }

        var previewWS = ws
        previewWS.splitWeights = newWeights
        let previewResult = LayoutEngine.computeWorkspaceLayout(
            workspace: previewWS,
            windowLookup: lastWindowLookup,
            bounds: display.visibleFrame,
            config: config
        )

        let activeWindowIDs = Set(ws.tiles.map(\.activeWindowID))
        var updates: [LiveFrameUpdate] = []
        updates.reserveCapacity(previewResult.frames.count)

        // Push ALL affected windows (neighbor tiles AND background stacked siblings) concurrently by PID.
        for (winID, targetRect) in previewResult.frames where winID != session.windowID {
            guard let axEl = snapshot.elements[winID],
                  let win = lastWindowLookup[winID]
            else {
                continue
            }
            let prevRect = session.lastPreviewedFrames[winID] ?? win.frame
            guard !prevRect.approximatelyEquals(targetRect, tolerance: 0.8) else {
                continue
            }
            session.lastPreviewedFrames[winID] = targetRect
            updates.append(
                LiveFrameUpdate(
                    windowID: winID,
                    pid: win.pid,
                    element: axEl,
                    appElement: snapshot.appElements[win.pid],
                    targetFrame: targetRect,
                    previousFrame: prevRect,
                    isPriorityForeground: activeWindowIDs.contains(winID)
                )
            )
        }

        if !updates.isEmpty {
            observer.suppressSelfMutations(duration: 0.25)
            liveFramePusher.push(updates: updates)
        }

        return newWeights
    }

    private func resolveDropTarget(
        at pointAX: Point,
        modifiers: NSEvent.ModifierFlags,
        sourceDisplayID: DisplayID,
        sourceSlotIndex: Int?,
        isOverflowFloat: Bool = false,
        snapshot: WindowSnapshot?
    ) -> DropTarget? {
        guard let snapshot else { return nil }
        guard let targetDisplay = snapshot.displays.first(where: { $0.frame.contains(pointAX) }) else {
            return nil
        }

        let outerPadding = max(0, preferences.preferences.tilingConfig.outerPadding)
        if !preferences.isDisplayEnabled(targetDisplay.id) {
            if targetDisplay.id == sourceDisplayID {
                return nil
            }
            return DropTarget(
                displayID: targetDisplay.id,
                targetSlot: nil,
                kind: .moveToScreen,
                axRect: targetDisplay.visibleFrame.insetBy(dx: outerPadding, dy: outerPadding),
                caption: "松手移至 \(targetDisplay.name)（自由模式）"
            )
        }

        let tileFrames = lastResultsByDisplay[targetDisplay.id]?.tileFrames ?? []
        let wantSwap = modifiers.contains(.command) && sourceSlotIndex != nil

        let matchedSlot: Int? = {
            if let exact = tileFrames.firstIndex(where: { $0.contains(pointAX) }) {
                return exact
            }
            guard !tileFrames.isEmpty else { return nil }
            return tileFrames.enumerated().min { lhs, rhs in
                let dl = hypot(lhs.element.midX - pointAX.x, lhs.element.midY - pointAX.y)
                let dr = hypot(rhs.element.midX - pointAX.x, rhs.element.midY - pointAX.y)
                return dl < dr
            }?.offset
        }()

        if targetDisplay.id == sourceDisplayID {
            if isOverflowFloat {
                return nil
            }
            guard let sourceSlot = sourceSlotIndex else {
                if let matchedSlot, tileFrames.indices.contains(matchedSlot) {
                    return DropTarget(
                        displayID: targetDisplay.id,
                        targetSlot: matchedSlot,
                        kind: .stack,
                        axRect: tileFrames[matchedSlot],
                        caption: "松手移入此区块"
                    )
                }
                return DropTarget(
                    displayID: targetDisplay.id,
                    targetSlot: nil,
                    kind: .moveToScreen,
                    axRect: targetDisplay.visibleFrame.insetBy(dx: outerPadding, dy: outerPadding),
                    caption: "松手并入平铺"
                )
            }

            let ws = workspaceState.workspace(for: targetDisplay.id)
            if ws.tiles.count < maxTiles(for: targetDisplay.id),
               ws.tiles.indices.contains(sourceSlot),
               ws.tiles[sourceSlot].count > 1,
               let splitTarget = splitNewTileTarget(
                   at: pointAX,
                   display: targetDisplay,
                   mode: layoutMode(for: targetDisplay.id),
                   slotCount: ws.tiles.count,
                   sourceSlot: sourceSlot,
                   matchedSlot: matchedSlot,
                   tileFrames: tileFrames
               )
            {
                return splitTarget
            }

            guard let matchedSlot, matchedSlot != sourceSlot, tileFrames.indices.contains(matchedSlot) else {
                return nil
            }
            let rect = tileFrames[matchedSlot]
            if wantSwap {
                return DropTarget(
                    displayID: targetDisplay.id,
                    targetSlot: matchedSlot,
                    kind: .swap,
                    axRect: rect,
                    caption: "松手交换窗口"
                )
            } else {
                return DropTarget(
                    displayID: targetDisplay.id,
                    targetSlot: matchedSlot,
                    kind: .stack,
                    axRect: rect,
                    caption: "松手移入此区块"
                )
            }
        }

        // Cross-display drop
        if wantSwap, let matchedSlot, tileFrames.indices.contains(matchedSlot) {
            return DropTarget(
                displayID: targetDisplay.id,
                targetSlot: matchedSlot,
                kind: .swap,
                axRect: tileFrames[matchedSlot],
                caption: "松手与 \(targetDisplay.name) 交换窗口"
            )
        }

        let targetWorkspace = workspaceState.workspace(for: targetDisplay.id)
        let targetLimit = maxTiles(for: targetDisplay.id)
        if targetWorkspace.tiles.count >= targetLimit,
           let matchedSlot,
           tileFrames.indices.contains(matchedSlot)
        {
            return DropTarget(
                displayID: targetDisplay.id,
                targetSlot: matchedSlot,
                kind: .stack,
                axRect: tileFrames[matchedSlot],
                caption: "松手移入 \(targetDisplay.name) 此区块"
            )
        }

        let highlightRect: Rect = {
            if let matchedSlot, tileFrames.indices.contains(matchedSlot) {
                return tileFrames[matchedSlot]
            }
            return targetDisplay.visibleFrame.insetBy(
                dx: outerPadding,
                dy: outerPadding
            )
        }()

        return DropTarget(
            displayID: targetDisplay.id,
            targetSlot: nil,
            kind: .moveToScreen,
            axRect: highlightRect,
            caption: "松手移至 \(targetDisplay.name)"
        )
    }

    private func splitNewTileTarget(
        at pointAX: Point,
        display: DisplayInfo,
        mode: LayoutMode,
        slotCount: Int,
        sourceSlot: Int,
        matchedSlot: Int?,
        tileFrames: [Rect]
    ) -> DropTarget? {
        let config = preferences.preferences.tilingConfig
        let padding = max(0, config.outerPadding)
        let gap = max(0, config.windowGap)
        let isVertical = (mode == .rows || display.formFactor == .portrait)

        if slotCount == 1 {
            let inner = display.visibleFrame.insetBy(dx: padding, dy: padding)
            if !isVertical {
                let relX = (pointAX.x - inner.minX) / max(1, inner.width)
                let halfW = max(40, (inner.width - gap) * 0.5)
                if relX <= 0.38 {
                    return DropTarget(
                        displayID: display.id,
                        targetSlot: 0,
                        kind: .splitNewTile,
                        axRect: Rect(x: inner.x, y: inner.y, width: halfW, height: inner.height),
                        caption: "松手拆出至左侧新框"
                    )
                }
                if relX >= 0.62 {
                    return DropTarget(
                        displayID: display.id,
                        targetSlot: 1,
                        kind: .splitNewTile,
                        axRect: Rect(x: inner.x + halfW + gap, y: inner.y, width: halfW, height: inner.height),
                        caption: "松手拆出至右侧新框"
                    )
                }
            } else {
                let relY = (pointAX.y - inner.minY) / max(1, inner.height)
                let halfH = max(40, (inner.height - gap) * 0.5)
                if relY <= 0.38 {
                    return DropTarget(
                        displayID: display.id,
                        targetSlot: 0,
                        kind: .splitNewTile,
                        axRect: Rect(x: inner.x, y: inner.y, width: inner.width, height: halfH),
                        caption: "松手拆出至上方新框"
                    )
                }
                if relY >= 0.62 {
                    return DropTarget(
                        displayID: display.id,
                        targetSlot: 1,
                        kind: .splitNewTile,
                        axRect: Rect(x: inner.x, y: inner.y + halfH + gap, width: inner.width, height: halfH),
                        caption: "松手拆出至下方新框"
                    )
                }
            }
            return nil
        }

        guard matchedSlot == sourceSlot, tileFrames.indices.contains(sourceSlot) else {
            return nil
        }
        let slotRect = tileFrames[sourceSlot]
        if !isVertical {
            let relX = (pointAX.x - slotRect.minX) / max(1, slotRect.width)
            let previewW = max(40, slotRect.width * 0.45)
            if relX <= 0.22 {
                return DropTarget(
                    displayID: display.id,
                    targetSlot: sourceSlot,
                    kind: .splitNewTile,
                    axRect: Rect(x: slotRect.x, y: slotRect.y, width: previewW, height: slotRect.height),
                    caption: "松手拆出至左侧新框"
                )
            }
            if relX >= 0.78 {
                return DropTarget(
                    displayID: display.id,
                    targetSlot: sourceSlot + 1,
                    kind: .splitNewTile,
                    axRect: Rect(x: slotRect.maxX - previewW, y: slotRect.y, width: previewW, height: slotRect.height),
                    caption: "松手拆出至右侧新框"
                )
            }
        } else {
            let relY = (pointAX.y - slotRect.minY) / max(1, slotRect.height)
            let previewH = max(40, slotRect.height * 0.45)
            if relY <= 0.22 {
                return DropTarget(
                    displayID: display.id,
                    targetSlot: sourceSlot,
                    kind: .splitNewTile,
                    axRect: Rect(x: slotRect.x, y: slotRect.y, width: slotRect.width, height: previewH),
                    caption: "松手拆出至上方新框"
                )
            }
            if relY >= 0.78 {
                return DropTarget(
                    displayID: display.id,
                    targetSlot: sourceSlot + 1,
                    kind: .splitNewTile,
                    axRect: Rect(x: slotRect.x, y: slotRect.maxY - previewH, width: slotRect.width, height: previewH),
                    caption: "松手拆出至下方新框"
                )
            }
        }
        return nil
    }

    // MARK: - Focus, Stack & Screen Migration Helpers

    private func focusWindow(id: WindowID, on displayID: DisplayID) {
        guard let snapshot = lastSnapshot,
              let axEl = snapshot.elements[id],
              let win = lastWindowLookup[id]
        else {
            retileAll()
            return
        }
        workspaceState.activateWindow(id, on: displayID)
        observer.suppressSelfMutations(duration: 0.25)
        accessibilityClient.raiseAndFocus(axEl, pid: win.pid)
        refreshFocusAndBorder()
    }

    private func moveAXWindowOntoDisplay(windowID: WindowID, targetDisplay: DisplayInfo) {
        let config = preferences.preferences.tilingConfig
        guard let snapshot = lastSnapshot,
              let axEl = snapshot.elements[windowID],
              let win = lastWindowLookup[windowID]
        else {
            return
        }
        let padding = max(0, config.outerPadding)
        let targetInner = targetDisplay.visibleFrame.insetBy(dx: padding, dy: padding)
        let initialTarget = Rect(
            x: targetInner.x,
            y: targetInner.y,
            width: min(win.frame.width, targetInner.width),
            height: min(win.frame.height, targetInner.height)
        )
        observer.suppressSelfMutations(duration: 0.3)
        _ = accessibilityClient.setFrame(
            initialTarget,
            for: axEl,
            appElement: snapshot.appElements[win.pid]
        )
    }

    private func moveWindowPhysicallyAndRetile(
        windowID: WindowID,
        from sourceDisplay: DisplayID,
        to targetDisplay: DisplayInfo,
        targetSlot: Int?,
        stack: Bool,
        shouldFocus: Bool = true
    ) {
        let config = preferences.preferences.tilingConfig
        workspaceState.moveWindow(
            windowID,
            from: sourceDisplay,
            to: targetDisplay.id,
            targetSlot: targetSlot,
            stack: stack,
            config: config
        )

        moveAXWindowOntoDisplay(windowID: windowID, targetDisplay: targetDisplay)
        if shouldFocus,
           let snapshot = lastSnapshot,
           let axEl = snapshot.elements[windowID],
           let win = lastWindowLookup[windowID]
        {
            accessibilityClient.raiseAndFocus(axEl, pid: win.pid)
        }

        retileAll()
    }

    // MARK: - Core Layout Reconciliation & Apply

    private func updateDisplaysAndFocusMetadata(from snapshot: WindowSnapshot) {
        lastSnapshot = snapshot
        lastWindowLookup = Dictionary(uniqueKeysWithValues: snapshot.windows.map { ($0.id, $0) })
        displays = snapshot.displays

        workspaceState.defaultLayoutMode = preferences.preferences.defaultLayoutMode
        workspaceState.defaultMaxTiles = preferences.preferences.tilingConfig.defaultMaxTiles
        let liveSet = snapshot.allLiveWindowIDs.isEmpty
            ? Set(snapshot.windows.map(\.id))
            : snapshot.allLiveWindowIDs
        workspaceState.pruneClosedWindows(liveWindowIDs: liveSet)

        if let focusedID = enumerator.focusedWindowID(in: snapshot),
           let window = lastWindowLookup[focusedID]
        {
            focusedWindow = window
            focusedAppBundleID = window.bundleID
            focusedAppName = window.appName
            activeDisplayID = window.displayID
        } else {
            focusedWindow = nil
            if let frontApp = NSWorkspace.shared.frontmostApplication,
               frontApp.bundleIdentifier != RuleEngine.selfBundleID
            {
                focusedAppBundleID = frontApp.bundleIdentifier
                focusedAppName = frontApp.localizedName
            } else {
                focusedAppBundleID = nil
                focusedAppName = nil
            }
            if let currentActive = activeDisplayID,
               snapshot.displays.contains(where: { $0.id == currentActive })
            {
                activeDisplayID = currentActive
            } else {
                activeDisplayID = snapshot.displays.first(where: \.isPrimary)?.id ?? snapshot.displays.first?.id
            }
        }
    }

    private func performLayoutPass(snapshot: WindowSnapshot, allowMinSizeRetry: Bool) {
        settleRecheckTask?.cancel()
        titleGraceTask?.cancel()

        let config = preferences.preferences.tilingConfig
        let now = Date()
        var overflowNames: [String] = []
        var appliedFrames: [WindowID: Rect] = [:]
        var resultsByDisplay: [DisplayID: LayoutResult] = [:]
        var allCenteredFloatIDs: Set<WindowID> = []
        var needsTitleGraceRecheck = false
        var learnedNewMinSize = false
        var didMutateAnyWindow = false
        let onScreenIDs = Set(snapshot.windows.map(\.id))

        pendingTitleRuleDeadlines = pendingTitleRuleDeadlines.filter { onScreenIDs.contains($0.key) && $0.value > now }
        pinnedDisplayOverrides = pinnedDisplayOverrides.filter { onScreenIDs.contains($0.key) && $0.value.deadline > now }

        if !pendingSetupTargets.isEmpty {
            if now >= (pendingSetupExpiry ?? .distantPast) {
                pendingSetupTargets.removeAll()
                pendingSetupExpiry = nil
            } else {
                routePendingSetupWindows(in: snapshot, config: config, now: now)
            }
        }

        for display in snapshot.displays {
            guard preferences.isDisplayEnabled(display.id) else {
                continue
            }
            let displayWindows = snapshot.windows.filter { window in
                let effectiveDisplayID = pinnedDisplayOverrides[window.id]?.displayID ?? window.displayID
                return effectiveDisplayID == display.id
            }
            let existingManaged = Set(workspaceState.workspace(for: display.id).allManagedWindowIDs)
            let tileable = displayWindows.filter { window in
                guard RuleEngine.classify(
                    window,
                    userRules: preferences.preferences.floatRules,
                    tempFloatingIDs: workspaceState.tempFloatingIDs
                ).isTileable else {
                    pendingTitleRuleDeadlines.removeValue(forKey: window.id)
                    return false
                }

                // Wait briefly before tiling newly created windows of apps that have active titleContains float rules.
                if !existingManaged.contains(window.id),
                   window.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   hasEnabledTitleFloatRule(for: window.bundleID)
                {
                    let deadline = pendingTitleRuleDeadlines[window.id] ?? now.addingTimeInterval(0.14)
                    pendingTitleRuleDeadlines[window.id] = deadline
                    if now < deadline {
                        needsTitleGraceRecheck = true
                        return false
                    }
                }
                pendingTitleRuleDeadlines.removeValue(forKey: window.id)
                return true
            }

            let mode = preferences.layoutMode(for: display.id)
            let maxTiles = maxTiles(for: display.id)
            let weights = preferences.splitWeights(for: display.id)

            workspaceState.setLayout(mode, for: display.id)
            workspaceState.setMaxTiles(maxTiles, for: display.id)
            workspaceState.setSplitWeights(weights, for: display.id)

            let allLiveSet = snapshot.allLiveWindowIDs.isEmpty
                ? Set(snapshot.windows.map(\.id))
                : snapshot.allLiveWindowIDs
            workspaceState.reconcile(
                tileableWindowIDs: tileable.map(\.id),
                for: display.id,
                config: config,
                allLiveWindowIDs: allLiveSet,
                onScreenWindowIDs: onScreenIDs
            )

            let ws = workspaceState.workspace(for: display.id)
            let result = LayoutEngine.computeWorkspaceLayout(
                workspace: ws,
                windowLookup: lastWindowLookup,
                bounds: display.visibleFrame,
                config: config
            )
            resultsByDisplay[display.id] = result
            let centeredSet = Set(result.centeredFloatWindowIDs)
            allCenteredFloatIDs.formUnion(centeredSet)

            for overflowID in result.overflowWindowIDs {
                if let win = lastWindowLookup[overflowID] {
                    overflowNames.append(win.appName)
                }
            }

            for (windowID, targetRect) in result.frames {
                guard let currentWindow = lastWindowLookup[windowID],
                      let axElement = snapshot.elements[windowID]
                else {
                    continue
                }

                if centeredSet.contains(windowID) {
                    if centeredFloatPositionedIDs.contains(windowID) {
                        appliedFrames[windowID] = currentWindow.frame
                        continue
                    }
                    centeredFloatPositionedIDs.insert(windowID)
                }

                if currentWindow.frame.approximatelyEquals(targetRect, tolerance: 2.0) {
                    appliedFrames[windowID] = currentWindow.frame
                    continue
                }

                didMutateAnyWindow = true
                observer.suppressSelfMutations(duration: 0.25)
                let appElement = snapshot.appElements[currentWindow.pid]
                let actual = accessibilityClient.setFrame(targetRect, for: axElement, appElement: appElement)
                let settledFrame = actual ?? targetRect
                appliedFrames[windowID] = settledFrame

                if !centeredSet.contains(windowID), config.respectMinimumSizes, let actual {
                    if preferences.recordBounceBack(
                        bundleID: currentWindow.bundleID,
                        requested: targetRect,
                        actual: actual,
                        confirmThreshold: 2
                    ) {
                        learnedNewMinSize = true
                    }
                }
            }

            // Ensure active window of each multi-window stack stays above hidden stack siblings.
            for slot in ws.tiles where slot.count > 1 {
                if let activeAX = snapshot.elements[slot.activeWindowID] {
                    accessibilityClient.raiseOnly(activeAX)
                }
            }
            if let zoomed = ws.zoomedWindowID, let zoomedAX = snapshot.elements[zoomed] {
                accessibilityClient.raiseOnly(zoomedAX)
            }
        }

        centeredFloatPositionedIDs = centeredFloatPositionedIDs.intersection(allCenteredFloatIDs)

        if needsTitleGraceRecheck {
            titleGraceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self, !self.isScreenLocked, self.dragSession == nil else { return }
                self.retileAll()
            }
        }

        if learnedNewMinSize && allowMinSizeRetry {
            let refreshed = enumerator.captureSnapshot(knownMinSizes: preferences.minSizeCache)
            updateDisplaysAndFocusMetadata(from: refreshed)
            performLayoutPass(snapshot: refreshed, allowMinSizeRetry: false)
            return
        }

        lastResultsByDisplay = resultsByDisplay
        lastOverflowWindowNames = overflowNames
        updateBorderTarget(from: snapshot, appliedFrames: appliedFrames)

        if didMutateAnyWindow {
            scheduleSettleRecheck()
        }
    }

    private func routePendingSetupWindows(
        in snapshot: WindowSnapshot,
        config: TilingConfig,
        now: Date
    ) {
        var managedEverywhere: Set<WindowID> = []
        for ws in workspaceState.workspaces.values {
            managedEverywhere.formUnion(ws.allManagedWindowIDs)
        }

        let candidates = snapshot.windows.filter { win in
            !managedEverywhere.contains(win.id)
                && RuleEngine.classify(
                    win,
                    userRules: preferences.preferences.floatRules,
                    tempFloatingIDs: workspaceState.tempFloatingIDs
                ).isTileable
        }

        for window in candidates {
            var bestIdx: Int?
            var bestScore = Int.min
            for (idx, target) in pendingSetupTargets.enumerated() {
                guard let score = SetupMatcher.matchScore(
                    matcher: target.matcher,
                    window: window,
                    targetDisplayID: target.displayID
                ) else {
                    continue
                }
                if score > bestScore {
                    bestScore = score
                    bestIdx = idx
                }
            }
            guard let matchedIdx = bestIdx else { continue }
            let target = pendingSetupTargets.remove(at: matchedIdx)
            if window.displayID != target.displayID {
                pinnedDisplayOverrides[window.id] = (target.displayID, now.addingTimeInterval(0.9))
            }
            workspaceState.placeWindow(
                window.id,
                on: target.displayID,
                preferredSlot: target.slotIndex,
                stackIfOccupied: target.isManuallyStacked,
                makeActive: target.makeActive,
                config: config
            )
            managedEverywhere.insert(window.id)
        }

        if pendingSetupTargets.isEmpty {
            pendingSetupExpiry = nil
            pendingSetupCleanupTask?.cancel()
            pendingSetupCleanupTask = nil
        }
    }

    private func scheduleSettleRecheck() {
        settleRecheckTask?.cancel()
        settleRecheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self, self.dragSession == nil else { return }
            self.refreshFocusAndBorder()
        }
    }

    private func updateBorderTarget(from snapshot: WindowSnapshot, appliedFrames: [WindowID: Rect]) {
        guard !isOverviewVisible else {
            borderTargetRect = nil
            focusedStackBadge = nil
            focusedStackWindows = []
            stackedTileOverlays = []
            isFocusedWindowZoomed = false
            return
        }

        updateStackedTileOverlays(from: snapshot, appliedFrames: appliedFrames)

        guard preferences.preferences.borderEnabled,
              !preferences.preferences.isPaused,
              !isDragging,
              let focused = focusedWindow,
              preferences.isDisplayEnabled(focused.displayID),
              snapshot.primaryHeight > 0
        else {
            borderTargetRect = nil
            focusedStackBadge = nil
            focusedStackWindows = []
            isFocusedWindowZoomed = false
            return
        }

        if let displayResult = lastResultsByDisplay[focused.displayID],
           displayResult.centeredFloatWindowIDs.contains(focused.id)
        {
            borderTargetRect = nil
            focusedStackBadge = nil
            focusedStackWindows = []
            isFocusedWindowZoomed = false
            return
        }

        let classification = RuleEngine.classify(
            focused,
            userRules: preferences.preferences.floatRules,
            tempFloatingIDs: workspaceState.tempFloatingIDs
        )
        guard classification.isTileable,
              workspaceState.slotIndex(containing: focused.id, on: focused.displayID) != nil
        else {
            borderTargetRect = nil
            focusedStackBadge = nil
            focusedStackWindows = []
            isFocusedWindowZoomed = false
            return
        }

        let ws = workspaceState.workspace(for: focused.displayID)
        isFocusedWindowZoomed = ws.zoomedWindowID == focused.id

        if let badge = lastResultsByDisplay[focused.displayID]?.stackBadges[focused.id] {
            focusedStackBadge = badge
            focusedStackWindows = badge.windowIDs.compactMap { lastWindowLookup[$0] }
        } else {
            focusedStackBadge = nil
            focusedStackWindows = []
        }

        let axRect = appliedFrames[focused.id]
            ?? enumerator.liveFrame(of: focused.id, in: snapshot)
            ?? focused.frame
        let (_, livePrimaryHeight) = DisplayGeometry.currentDisplays()
        let primaryHeight = livePrimaryHeight > 0 ? livePrimaryHeight : snapshot.primaryHeight
        let appKitRect = DisplayGeometry.axToAppKit(axRect, primaryHeight: primaryHeight)
        borderTargetRect = Rect(
            x: Double(appKitRect.origin.x),
            y: Double(appKitRect.origin.y),
            width: Double(appKitRect.size.width),
            height: Double(appKitRect.size.height)
        )
    }

    private func updateStackedTileOverlays(from snapshot: WindowSnapshot, appliedFrames: [WindowID: Rect]) {
        guard permissionManager.isTrusted,
              preferences.preferences.stackHoverBarEnabled,
              !preferences.preferences.isPaused,
              !isDragging,
              !isOverviewVisible
        else {
            stackedTileOverlays = []
            return
        }

        let (_, livePrimaryHeight) = DisplayGeometry.currentDisplays()
        let primaryHeight = livePrimaryHeight > 0 ? livePrimaryHeight : snapshot.primaryHeight
        guard primaryHeight > 0 else {
            stackedTileOverlays = []
            return
        }

        let focusedID = focusedWindow?.id
        var items: [StackedTileOverlayItem] = []

        for display in snapshot.displays {
            guard preferences.isDisplayEnabled(display.id),
                  layoutMode(for: display.id) != .free
            else {
                continue
            }

            let ws = workspaceState.workspace(for: display.id)
            let result = lastResultsByDisplay[display.id]
            let canUnstackOnDisplay = ws.tiles.count < maxTiles(for: display.id)

            for (slotIdx, slot) in ws.tiles.enumerated() where slot.windowIDs.count > 1 {
                if let zoomed = ws.zoomedWindowID, !slot.contains(zoomed) {
                    continue
                }

                let resolvedAXRect: Rect? = {
                    if let zoomed = ws.zoomedWindowID, slot.contains(zoomed) {
                        return result?.frames[zoomed]
                            ?? appliedFrames[zoomed]
                            ?? enumerator.liveFrame(of: zoomed, in: snapshot)
                            ?? lastWindowLookup[zoomed]?.frame
                    }
                    if let applied = appliedFrames[slot.activeWindowID] {
                        return applied
                    }
                    if let tileFrames = result?.tileFrames, tileFrames.indices.contains(slotIdx) {
                        return tileFrames[slotIdx]
                    }
                    return enumerator.liveFrame(of: slot.activeWindowID, in: snapshot)
                        ?? lastWindowLookup[slot.activeWindowID]?.frame
                }()

                guard let tileRectAX = resolvedAXRect,
                      tileRectAX.width > 40,
                      tileRectAX.height > 40
                else {
                    continue
                }

                let windowItems: [OverviewWindowItem] = slot.windowIDs.compactMap { winID in
                    guard let win = lastWindowLookup[winID] else { return nil }
                    return OverviewWindowItem(
                        id: win.id,
                        pid: win.pid,
                        bundleID: win.bundleID,
                        appName: win.appName,
                        title: win.title,
                        isActiveInSlot: win.id == slot.activeWindowID,
                        isFocused: win.id == focusedID,
                        displayID: display.id,
                        slotIndex: slotIdx
                    )
                }
                guard windowItems.count > 1 else { continue }

                let appKitCGRect = DisplayGeometry.axToAppKit(tileRectAX, primaryHeight: primaryHeight)
                let tileRectAppKit = Rect(
                    x: Double(appKitCGRect.origin.x),
                    y: Double(appKitCGRect.origin.y),
                    width: Double(appKitCGRect.size.width),
                    height: Double(appKitCGRect.size.height)
                )

                items.append(
                    StackedTileOverlayItem(
                        displayID: display.id,
                        slotIndex: slotIdx,
                        tileFrameAX: tileRectAX,
                        tileFrameAppKit: tileRectAppKit,
                        activeWindowID: slot.activeWindowID,
                        activeIndex: slot.activeIndex,
                        isFocusedTile: focusedWindow?.displayID == display.id && (focusedID.map { slot.contains($0) } ?? false),
                        canUnstack: canUnstackOnDisplay,
                        windows: windowItems
                    )
                )
            }
        }

        stackedTileOverlays = items
    }

    private func buildOverviewSnapshot(from snapshot: WindowSnapshot) -> OverviewSnapshot {
        let config = preferences.preferences.tilingConfig
        let focusedID = focusedWindow?.id
        var sections: [OverviewDisplaySection] = []

        for display in snapshot.displays {
            let isEnabled = preferences.isDisplayEnabled(display.id)
            let mode = layoutMode(for: display.id)
            let limit = maxTiles(for: display.id)
            let displayWindows = snapshot.windows.filter { $0.displayID == display.id }

            var tileGroups: [OverviewTileGroup] = []
            var groupedIDs: Set<WindowID> = []

            if isEnabled && mode != .free {
                var ws = workspaceState.workspace(for: display.id)
                ws.layoutMode = mode
                ws.maxTiles = limit
                ws.splitWeights = preferences.splitWeights(for: display.id)

                let layoutResult: LayoutResult = {
                    if let cached = lastResultsByDisplay[display.id],
                       cached.tileFrames.count == ws.tiles.count
                    {
                        return cached
                    }
                    return LayoutEngine.computeWorkspaceLayout(
                        workspace: ws,
                        windowLookup: lastWindowLookup,
                        bounds: display.visibleFrame,
                        config: config
                    )
                }()

                let normalizedRects = LayoutEngine.normalizedTileRects(
                    tileFrames: layoutResult.tileFrames,
                    in: display.visibleFrame
                )

                for (slotIdx, slot) in ws.tiles.enumerated() {
                    let windowItems: [OverviewWindowItem] = slot.windowIDs.compactMap { winID in
                        guard let win = lastWindowLookup[winID] else { return nil }
                        groupedIDs.insert(winID)
                        return OverviewWindowItem(
                            id: win.id,
                            pid: win.pid,
                            bundleID: win.bundleID,
                            appName: win.appName,
                            title: win.title,
                            isActiveInSlot: win.id == slot.activeWindowID,
                            isFocused: win.id == focusedID,
                            displayID: display.id,
                            slotIndex: slotIdx
                        )
                    }
                    guard !windowItems.isEmpty else { continue }

                    let normRect: Rect = normalizedRects.indices.contains(slotIdx)
                        ? normalizedRects[slotIdx]
                        : Rect(
                            x: Double(slotIdx) / Double(max(1, ws.tiles.count)),
                            y: 0,
                            width: 1.0 / Double(max(1, ws.tiles.count)),
                            height: 1
                        )

                    let isZoomedSlot = ws.zoomedWindowID.map { slot.contains($0) } ?? false
                    tileGroups.append(
                        OverviewTileGroup(
                            displayID: display.id,
                            slotIndex: slotIdx,
                            normalizedRect: normRect,
                            isManuallyStacked: slot.isManuallyStacked,
                            isZoomed: isZoomedSlot,
                            activeWindowID: slot.activeWindowID,
                            windows: windowItems
                        )
                    )
                }
            }

            let floatingItems: [OverviewWindowItem] = displayWindows.compactMap { win in
                guard !groupedIDs.contains(win.id),
                      !win.isMinimized,
                      win.role == "AXWindow",
                      win.subrole == nil || win.subrole == "AXStandardWindow"
                else {
                    return nil
                }
                return OverviewWindowItem(
                    id: win.id,
                    pid: win.pid,
                    bundleID: win.bundleID,
                    appName: win.appName,
                    title: win.title,
                    isActiveInSlot: true,
                    isFocused: win.id == focusedID,
                    displayID: display.id,
                    slotIndex: -1
                )
            }

            sections.append(
                OverviewDisplaySection(
                    display: display,
                    layoutMode: mode,
                    maxTiles: limit,
                    isEnabled: isEnabled,
                    isActiveDisplay: display.id == activeDisplayID,
                    tiles: tileGroups,
                    floatingWindows: floatingItems
                )
            )
        }

        return OverviewSnapshot(
            displays: sections,
            focusedWindowID: focusedID,
            activeDisplayID: activeDisplayID
        )
    }

    private func hasEnabledTitleFloatRule(for bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return preferences.preferences.floatRules.contains { rule in
            guard rule.isEnabled && rule.bundleID == bundleID else { return false }
            let fragment = rule.titleContains?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !fragment.isEmpty
        }
    }
}
