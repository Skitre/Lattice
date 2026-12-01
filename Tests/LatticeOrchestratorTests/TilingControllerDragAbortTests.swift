import ApplicationServices
import Foundation
import LatticeCore
@testable import LatticeOrchestrator
import LatticeSystem
import Testing

private final class MockControllerLiveBackend: LiveFrameBackend, @unchecked Sendable {
    enum Event: Equatable {
        case setEnhancedUI(Bool)
        case setSize(WindowID, Size)
        case setPosition(WindowID, Point)
        case readSize(WindowID)
        case raiseWindow(WindowID)
    }

    private let lock = NSLock()
    var enhancedUIEnabled = true
    private(set) var events: [Event] = []
    private(set) var lastSizes: [WindowID: Size] = [:]
    private(set) var lastPositions: [WindowID: Point] = [:]

    func readEnhancedUI(on appElement: AXUIElement) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return enhancedUIEnabled
    }

    func setEnhancedUI(_ enabled: Bool, on appElement: AXUIElement) {
        lock.lock()
        enhancedUIEnabled = enabled
        events.append(.setEnhancedUI(enabled))
        lock.unlock()
    }

    func setSize(_ size: Size, on element: AXUIElement, windowID: WindowID) {
        lock.lock()
        lastSizes[windowID] = size
        events.append(.setSize(windowID, size))
        lock.unlock()
    }

    func setPosition(_ point: Point, on element: AXUIElement, windowID: WindowID) {
        lock.lock()
        lastPositions[windowID] = point
        events.append(.setPosition(windowID, point))
        lock.unlock()
    }

    func readSize(on element: AXUIElement, windowID: WindowID) -> Size? {
        lock.lock()
        defer { lock.unlock() }
        events.append(.readSize(windowID))
        return lastSizes[windowID]
    }

    func raiseWindow(on element: AXUIElement, windowID: WindowID) {
        lock.lock()
        events.append(.raiseWindow(windowID))
        lock.unlock()
    }

    func snapshotEvents() -> [Event] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }

    func isEnhancedUIEnabled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return enhancedUIEnabled
    }

    func frame(for windowID: WindowID) -> Rect? {
        lock.lock()
        defer { lock.unlock() }
        guard let pos = lastPositions[windowID], let size = lastSizes[windowID] else { return nil }
        return Rect(origin: pos, size: size)
    }
}

@MainActor
@Suite("TilingController Drag Abort")
struct TilingControllerDragAbortTests {
    private struct Fixture {
        let controller: TilingController
        let backend: MockControllerLiveBackend
        let divider: TileDivider
        let initialLeftFrame: Rect
        let initialRightFrame: Rect
        let tempDir: URL

        @MainActor
        func cleanup() {
            controller.stop()
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeTwoColumnStackedFixture() -> Fixture {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lattice-orchestrator-tests-\(UUID().uuidString)", isDirectory: true)
        let prefs = PreferencesStore(baseDirectory: tempDir)
        prefs.preferences.defaultLayoutMode = .columns
        prefs.preferences.tilingConfig.outerPadding = 12
        prefs.preferences.tilingConfig.windowGap = 12

        let permissions = PermissionManager(trustChecker: { true })
        let backend = MockControllerLiveBackend()
        let pusher = LiveFramePusher(backend: backend)
        let controller = TilingController(
            preferences: prefs,
            permissionManager: permissions,
            liveFramePusher: pusher
        )

        let displayID: DisplayID = 101
        let bounds = Rect(x: 0, y: 0, width: 1600, height: 1000)
        let display = DisplayInfo(
            id: displayID,
            name: "Test Display",
            frame: bounds,
            visibleFrame: bounds,
            isPrimary: true,
            isBuiltIn: true
        )

        var ws = DisplayWorkspace(displayID: displayID, layoutMode: .columns, maxTiles: 2)
        ws.tiles = [
            TileSlot(windowIDs: [10, 11], activeWindowID: 10), // Slot 0: active=10, hidden background=11
            TileSlot(windowIDs: [20], activeWindowID: 20),     // Slot 1: active=20
        ]

        let initialLayout = LayoutEngine.computeWorkspaceLayout(
            workspace: ws,
            windowLookup: [:],
            bounds: bounds,
            config: prefs.preferences.tilingConfig
        )
        let leftFrame = initialLayout.tileFrames[0]
        let rightFrame = initialLayout.tileFrames[1]

        let w10 = ManagedWindow(
            id: 10,
            pid: 5001,
            bundleID: "com.example.leftfront",
            appName: "LeftFront",
            title: "Front",
            frame: leftFrame,
            displayID: displayID
        )
        let w11 = ManagedWindow(
            id: 11,
            pid: 5002,
            bundleID: "com.example.leftback",
            appName: "LeftBack",
            title: "Back",
            frame: leftFrame,
            displayID: displayID
        )
        let w20 = ManagedWindow(
            id: 20,
            pid: 5003,
            bundleID: "com.example.right",
            appName: "RightApp",
            title: "Right",
            frame: rightFrame,
            displayID: displayID
        )

        let ax10 = AXUIElementCreateApplication(5001)
        let ax11 = AXUIElementCreateApplication(5002)
        let ax20 = AXUIElementCreateApplication(5003)

        let snapshot = WindowSnapshot(
            windows: [w10, w11, w20],
            allLiveWindowIDs: [10, 11, 20],
            elements: [10: ax10, 11: ax11, 20: ax20],
            appElements: [5001: ax10, 5002: ax11, 5003: ax20],
            displays: [display],
            primaryHeight: bounds.height
        )

        controller.seedTestState(
            snapshot: snapshot,
            workspace: ws,
            layoutResult: initialLayout,
            focusedWindow: w10
        )

        let dividers = SplitResizer.computeDividers(
            workspace: ws,
            tileFrames: initialLayout.tileFrames,
            bounds: bounds,
            config: prefs.preferences.tilingConfig
        )
        let divider = dividers[0]

        return Fixture(
            controller: controller,
            backend: backend,
            divider: divider,
            initialLeftFrame: leftFrame,
            initialRightFrame: rightFrame,
            tempDir: tempDir
        )
    }

    @Test("Preview divider drag performs 0 AX writes mid-drag and finishDividerDrag commits all foreground + stacked windows in one parallel burst")
    func previewDividerDragAndOneShotCommit() {
        let fixture = makeTwoColumnStackedFixture()
        defer { fixture.cleanup() }

        let beginPreview = fixture.controller.beginDividerDrag(fixture.divider, at: Point(x: 800, y: 500))
        #expect(beginPreview != nil)
        #expect(beginPreview?.tileRectsAppKit.count == 2)
        #expect(beginPreview?.highlightedSlotIndices == [0, 1])
        #expect(beginPreview?.ratioLabel == "50% · 50%")
        #expect(fixture.controller.isDragging)
        #expect(fixture.controller.isDividerDragging)
        #expect(fixture.controller.isInteractionPausedForTesting)
        #expect(fixture.controller.hasActiveDividerDragForTesting)

        let movedPreview = fixture.controller.updateDividerDrag(at: Point(x: 620, y: 500))
        #expect(movedPreview != nil)
        if let beginPreview, let movedPreview {
            #expect(movedPreview.tileRectsAppKit[0].width < beginPreview.tileRectsAppKit[0].width)
            #expect(movedPreview.tileRectsAppKit[1].width > beginPreview.tileRectsAppKit[1].width)
        }
        // Strictly 0 AX IPCs while dragging!
        #expect(fixture.backend.snapshotEvents().isEmpty)

        fixture.controller.finishDividerDrag(at: Point(x: 620, y: 500))

        #expect(!fixture.controller.isDragging)
        #expect(!fixture.controller.isDividerDragging)
        #expect(!fixture.controller.hasActiveDividerDragForTesting)
        #expect(!fixture.controller.isInteractionPausedForTesting)
        #expect(fixture.backend.isEnhancedUIEnabled())

        let leftApplied = fixture.backend.frame(for: 10)
        let backApplied = fixture.backend.frame(for: 11)
        let rightApplied = fixture.backend.frame(for: 20)
        #expect(leftApplied != nil && backApplied != nil && rightApplied != nil)
        #expect(leftApplied?.approximatelyEquals(backApplied ?? .zero, tolerance: 0.5) == true)
        #expect((leftApplied?.width ?? 0) < fixture.initialLeftFrame.width)
        #expect((rightApplied?.width ?? 0) > fixture.initialRightFrame.width)

        // Active window 10 must be raised after restoring stacked background window 11.
        let events = fixture.backend.snapshotEvents()
        let lastMove11 = events.lastIndex {
            if case .setSize(11, _) = $0 { return true }
            if case .setPosition(11, _) = $0 { return true }
            return false
        }
        let raise10 = events.lastIndex { $0 == .raiseWindow(10) }
        #expect(lastMove11 != nil && raise10 != nil)
        if let m = lastMove11, let r = raise10 {
            #expect(m < r)
        }
    }

    @Test("togglePause mid-divider-drag clears session with 0 AX writes and suppresses reconcile")
    func togglePauseAbortsDividerDragCleanly() {
        let fixture = makeTwoColumnStackedFixture()
        defer { fixture.cleanup() }

        #expect(fixture.controller.beginDividerDrag(fixture.divider, at: Point(x: 800, y: 500)) != nil)
        #expect(fixture.controller.updateDividerDrag(at: Point(x: 620, y: 500)) != nil)

        fixture.controller.togglePause()

        #expect(fixture.controller.preferences.preferences.isPaused)
        #expect(!fixture.controller.isDragging)
        #expect(!fixture.controller.isDividerDragging)
        #expect(!fixture.controller.hasActiveDividerDragForTesting)
        #expect(!fixture.controller.isInteractionPausedForTesting)
        #expect(!fixture.controller.hasPendingSettleRecheckForTesting)
        #expect(fixture.backend.snapshotEvents().isEmpty)
        #expect(fixture.controller.updateDividerDrag(at: Point(x: 540, y: 500)) == nil)
    }

    @Test("openOverview mid-divider-drag unwinds preview session cleanly with 0 AX writes and suppresses reconcile")
    func openOverviewAbortsDividerDragCleanly() {
        let fixture = makeTwoColumnStackedFixture()
        defer { fixture.cleanup() }

        #expect(fixture.controller.beginDividerDrag(fixture.divider, at: Point(x: 800, y: 500)) != nil)
        #expect(fixture.controller.updateDividerDrag(at: Point(x: 960, y: 500)) != nil)

        fixture.controller.openOverview()

        #expect(fixture.controller.isOverviewVisible)
        #expect(!fixture.controller.isDragging)
        #expect(!fixture.controller.isDividerDragging)
        #expect(!fixture.controller.hasActiveDividerDragForTesting)
        #expect(!fixture.controller.isInteractionPausedForTesting)
        #expect(!fixture.controller.hasPendingSettleRecheckForTesting)
        #expect(fixture.backend.snapshotEvents().isEmpty)
    }

    @Test("Non-retiling hotkey and Space change mid-divider-drag unwind preview session cleanly")
    func hotkeyAndSpaceChangeAbortPreviewDragCleanly() {
        let fixture = makeTwoColumnStackedFixture()
        defer { fixture.cleanup() }

        #expect(fixture.controller.beginDividerDrag(fixture.divider, at: Point(x: 800, y: 500)) != nil)
        #expect(fixture.controller.updateDividerDrag(at: Point(x: 640, y: 500)) != nil)

        fixture.controller.dispatchHotKeyForTesting(.focusLeft)
        #expect(!fixture.controller.isDragging)
        #expect(!fixture.controller.isDividerDragging)
        #expect(!fixture.controller.hasActiveDividerDragForTesting)
        #expect(!fixture.controller.isInteractionPausedForTesting)
        #expect(fixture.backend.snapshotEvents().isEmpty)

        #expect(fixture.controller.beginDividerDrag(fixture.divider, at: Point(x: 800, y: 500)) != nil)
        #expect(fixture.controller.updateDividerDrag(at: Point(x: 680, y: 500)) != nil)

        fixture.controller.dispatchSystemEventForTesting(.spaceChanged)
        #expect(!fixture.controller.isDragging)
        #expect(!fixture.controller.isDividerDragging)
        #expect(!fixture.controller.hasActiveDividerDragForTesting)
        #expect(!fixture.controller.isInteractionPausedForTesting)
        #expect(fixture.backend.snapshotEvents().isEmpty)
    }

    @Test("Trailing finishCardDrag and cancelCardDrag after external abort do not clobber another active drag session")
    func trailingCardDragCallbacksAreScopedToActiveCardSession() {
        let fixture = makeTwoColumnStackedFixture()
        defer { fixture.cleanup() }

        fixture.controller.beginCardDrag(windowID: 11, sourceDisplayID: 101, sourceSlotIndex: 0)
        #expect(fixture.controller.isCardDragging)
        #expect(fixture.controller.hasActiveCardDragForTesting)
        #expect(fixture.controller.isInteractionPausedForTesting)

        #expect(fixture.controller.beginDividerDrag(fixture.divider, at: Point(x: 800, y: 500)) != nil)
        #expect(!fixture.controller.isCardDragging)
        #expect(!fixture.controller.hasActiveCardDragForTesting)
        #expect(fixture.controller.isDividerDragging)
        #expect(fixture.controller.isInteractionPausedForTesting)

        fixture.controller.finishCardDrag(at: Point(x: 900, y: 500), modifiers: [])
        fixture.controller.cancelCardDrag()

        #expect(fixture.controller.isDividerDragging)
        #expect(fixture.controller.hasActiveDividerDragForTesting)
        #expect(fixture.controller.isInteractionPausedForTesting)

        fixture.controller.cancelDividerDrag()
        #expect(!fixture.controller.isDividerDragging)
        #expect(!fixture.controller.isInteractionPausedForTesting)
    }
}
