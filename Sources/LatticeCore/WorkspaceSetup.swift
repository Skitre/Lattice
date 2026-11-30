import Foundation

/// Identifies a window saved inside a setup slot by its bundle identifier and optional title hint.
public struct SetupWindowMatcher: Codable, Equatable, Hashable, Sendable {
    public var bundleID: String
    public var appName: String
    public var titleHint: String

    public init(bundleID: String, appName: String, titleHint: String = "") {
        self.bundleID = bundleID
        self.appName = appName
        self.titleHint = titleHint
    }
}

/// Snapshot of a single tile slot and its stacked windows inside a saved setup.
public struct SetupTileSlot: Codable, Equatable, Sendable {
    public var windows: [SetupWindowMatcher]
    public var activeIndex: Int
    public var isManuallyStacked: Bool

    public init(
        windows: [SetupWindowMatcher],
        activeIndex: Int = 0,
        isManuallyStacked: Bool = false
    ) {
        self.windows = windows
        if windows.isEmpty {
            self.activeIndex = 0
        } else {
            self.activeIndex = min(max(0, activeIndex), windows.count - 1)
        }
        self.isManuallyStacked = isManuallyStacked && windows.count > 1
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let windows = try container.decodeIfPresent([SetupWindowMatcher].self, forKey: .windows) ?? []
        let activeIndex = try container.decodeIfPresent(Int.self, forKey: .activeIndex) ?? 0
        let manual = try container.decodeIfPresent(Bool.self, forKey: .isManuallyStacked) ?? false
        self.init(windows: windows, activeIndex: activeIndex, isManuallyStacked: manual)
    }
}

/// Snapshot of a single display's layout configuration, split proportions, and window slots.
public struct SetupDisplaySnapshot: Codable, Equatable, Sendable {
    public var displayID: DisplayID
    public var displayName: String
    public var isPrimary: Bool
    public var isBuiltIn: Bool
    public var formFactor: ScreenFormFactor
    public var layoutMode: LayoutMode
    public var isEnabled: Bool
    public var maxTiles: Int
    public var splitWeights: SplitWeights
    public var slots: [SetupTileSlot]

    public init(
        displayID: DisplayID,
        displayName: String,
        isPrimary: Bool,
        isBuiltIn: Bool,
        formFactor: ScreenFormFactor,
        layoutMode: LayoutMode,
        isEnabled: Bool,
        maxTiles: Int,
        splitWeights: SplitWeights,
        slots: [SetupTileSlot]
    ) {
        self.displayID = displayID
        self.displayName = displayName
        self.isPrimary = isPrimary
        self.isBuiltIn = isBuiltIn
        self.formFactor = formFactor
        self.layoutMode = layoutMode
        self.isEnabled = isEnabled
        self.maxTiles = min(5, max(1, maxTiles))
        self.splitWeights = splitWeights
        self.slots = slots
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.displayID = try container.decode(DisplayID.self, forKey: .displayID)
        self.displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? "Display \(displayID)"
        self.isPrimary = try container.decodeIfPresent(Bool.self, forKey: .isPrimary) ?? false
        self.isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        self.formFactor = try container.decodeIfPresent(ScreenFormFactor.self, forKey: .formFactor) ?? .standard
        self.layoutMode = try container.decodeIfPresent(LayoutMode.self, forKey: .layoutMode) ?? .grid
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? (self.layoutMode != .free)
        let decodedMax = try container.decodeIfPresent(Int.self, forKey: .maxTiles) ?? 3
        self.maxTiles = min(5, max(1, decodedMax))
        self.splitWeights = try container.decodeIfPresent(SplitWeights.self, forKey: .splitWeights) ?? SplitWeights()
        self.slots = try container.decodeIfPresent([SetupTileSlot].self, forKey: .slots) ?? []
    }
}

/// Named multi-display workspace preset capturing layouts, split ratios, stacked slots, and optional shortcut.
public struct WorkspaceSetup: Codable, Equatable, Identifiable, Sendable {
    public static let availableIconNames: [String] = [
        "rectangle.3.group",
        "laptopcomputer",
        "chevron.left.forwardslash.chevron.right",
        "doc.text",
        "video",
        "paintbrush",
        "terminal",
        "sparkles",
    ]

    public var id: UUID
    public var name: String
    public var iconName: String
    public var displays: [SetupDisplaySnapshot]
    public var launchMissingApps: Bool
    public var shortcut: ShortcutCombo?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        iconName: String = "rectangle.3.group",
        displays: [SetupDisplaySnapshot],
        launchMissingApps: Bool = true,
        shortcut: ShortcutCombo? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.displays = displays
        self.launchMissingApps = launchMissingApps
        self.shortcut = shortcut
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decode(String.self, forKey: .name)
        self.iconName = try container.decodeIfPresent(String.self, forKey: .iconName) ?? "rectangle.3.group"
        self.displays = try container.decodeIfPresent([SetupDisplaySnapshot].self, forKey: .displays) ?? []
        self.launchMissingApps = try container.decodeIfPresent(Bool.self, forKey: .launchMissingApps) ?? true
        self.shortcut = try container.decodeIfPresent(ShortcutCombo.self, forKey: .shortcut)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? self.createdAt
    }

    public var shortcutStorageKey: String {
        "setup.\(id.uuidString)"
    }

    /// Deduplicated apps in slot appearance order for summary badges.
    public var uniqueApps: [(bundleID: String, appName: String)] {
        var seen: Set<String> = []
        var apps: [(bundleID: String, appName: String)] = []
        for display in displays {
            for slot in display.slots {
                for win in slot.windows where !win.bundleID.isEmpty && !seen.contains(win.bundleID) {
                    seen.insert(win.bundleID)
                    apps.append((bundleID: win.bundleID, appName: win.appName))
                }
            }
        }
        return apps
    }
}

/// Lightweight display descriptor used by pure-Swift setup matching logic.
public struct SetupDisplayDescriptor: Equatable, Sendable {
    public var id: DisplayID
    public var name: String
    public var isPrimary: Bool
    public var isBuiltIn: Bool
    public var formFactor: ScreenFormFactor

    public init(
        id: DisplayID,
        name: String,
        isPrimary: Bool,
        isBuiltIn: Bool,
        formFactor: ScreenFormFactor
    ) {
        self.id = id
        self.name = name
        self.isPrimary = isPrimary
        self.isBuiltIn = isBuiltIn
        self.formFactor = formFactor
    }
}

/// Target slot reservation for a window expected to appear after launching a missing app.
public struct PendingSetupWindowTarget: Equatable, Sendable {
    public var displayID: DisplayID
    public var slotIndex: Int
    public var matcher: SetupWindowMatcher
    public var makeActive: Bool
    public var isManuallyStacked: Bool

    public init(
        displayID: DisplayID,
        slotIndex: Int,
        matcher: SetupWindowMatcher,
        makeActive: Bool,
        isManuallyStacked: Bool
    ) {
        self.displayID = displayID
        self.slotIndex = slotIndex
        self.matcher = matcher
        self.makeActive = makeActive
        self.isManuallyStacked = isManuallyStacked
    }
}

/// Computed execution plan produced when applying a WorkspaceSetup onto live displays and windows.
public struct SetupRestorePlan: Equatable, Sendable {
    public var displayMappings: [DisplayID: SetupDisplaySnapshot]
    public var resolvedSlotsByDisplay: [DisplayID: [TileSlot]]
    public var windowDisplayMoves: [WindowID: DisplayID]
    public var pendingTargets: [PendingSetupWindowTarget]
    public var missingBundleIDsToLaunch: [String]

    public init(
        displayMappings: [DisplayID: SetupDisplaySnapshot] = [:],
        resolvedSlotsByDisplay: [DisplayID: [TileSlot]] = [:],
        windowDisplayMoves: [WindowID: DisplayID] = [:],
        pendingTargets: [PendingSetupWindowTarget] = [],
        missingBundleIDsToLaunch: [String] = []
    ) {
        self.displayMappings = displayMappings
        self.resolvedSlotsByDisplay = resolvedSlotsByDisplay
        self.windowDisplayMoves = windowDisplayMoves
        self.pendingTargets = pendingTargets
        self.missingBundleIDsToLaunch = missingBundleIDsToLaunch
    }
}
