import Foundation

public typealias WindowID = UInt32
public typealias DisplayID = UInt32

/// Supported tiling layouts for each display, plus manual free mode.
public enum LayoutMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case grid
    case columns
    case rows
    case side
    case free

    public static var tilingCases: [LayoutMode] {
        [.grid, .columns, .rows, .side]
    }

    public var id: String { rawValue }

    public var isFreeMode: Bool { self == .free }

    public var displayName: String {
        switch self {
        case .grid: "网格"
        case .columns: "分栏"
        case .rows: "分行"
        case .side: "侧栏"
        case .free: "自由"
        }
    }

    public var englishName: String {
        switch self {
        case .grid: "Grid"
        case .columns: "Columns"
        case .rows: "Rows"
        case .side: "Side"
        case .free: "Free"
        }
    }

    public var symbolName: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .columns: "rectangle.split.3x1"
        case .rows: "rectangle.split.1x2"
        case .side: "sidebar.left"
        case .free: "hand.draw"
        }
    }

    public var shortcutHint: String {
        switch self {
        case .grid: "⌃⌥1"
        case .columns: "⌃⌥2"
        case .rows: "⌃⌥3"
        case .side: "⌃⌥4"
        case .free: ""
        }
    }
}

/// Physical screen aspect classification used to select tailored layout presets.
public enum ScreenFormFactor: String, CaseIterable, Codable, Sendable {
    case standard
    case ultrawide
    case portrait

    public var displayName: String {
        switch self {
        case .standard: "标准屏"
        case .ultrawide: "超宽屏"
        case .portrait: "竖屏"
        }
    }
}

/// Strategy when a screen has reached its `maxTiles` capacity.
public enum FullScreenBehavior: String, CaseIterable, Codable, Identifiable, Sendable {
    case stack
    case floatCenter

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .stack: "叠放入区块"
        case .floatCenter: "居中浮动"
        }
    }
}

/// Where newly opened windows enter the layout.
public enum NewWindowPlacement: String, CaseIterable, Codable, Identifiable, Sendable {
    case mainTile
    case lastTile

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mainTile: "占据主区块"
        case .lastTile: "排在末尾"
        }
    }
}

/// Cardinal directions for focus navigation and window swapping.
public enum Direction: String, CaseIterable, Codable, Sendable {
    case left
    case right
    case up
    case down
}

/// A single tile slot that can hold one visible active window and zero or more stacked windows behind it.
public struct TileSlot: Codable, Equatable, Sendable {
    public var windowIDs: [WindowID]
    public var activeWindowID: WindowID
    public var isManuallyStacked: Bool

    public init(
        windowIDs: [WindowID],
        activeWindowID: WindowID? = nil,
        isManuallyStacked: Bool = false
    ) {
        self.windowIDs = windowIDs
        if let activeWindowID, windowIDs.contains(activeWindowID) {
            self.activeWindowID = activeWindowID
        } else {
            self.activeWindowID = windowIDs.first ?? 0
        }
        self.isManuallyStacked = isManuallyStacked && windowIDs.count > 1
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let ids = try container.decode([WindowID].self, forKey: .windowIDs)
        let active = try container.decode(WindowID.self, forKey: .activeWindowID)
        let manual = try container.decodeIfPresent(Bool.self, forKey: .isManuallyStacked) ?? false
        self.init(windowIDs: ids, activeWindowID: active, isManuallyStacked: manual)
    }

    public var count: Int { windowIDs.count }

    public var activeIndex: Int {
        windowIDs.firstIndex(of: activeWindowID) ?? 0
    }

    public func contains(_ windowID: WindowID) -> Bool {
        windowIDs.contains(windowID)
    }

    public mutating func activate(_ windowID: WindowID) {
        guard windowIDs.contains(windowID) else { return }
        activeWindowID = windowID
    }

    @discardableResult
    public mutating func cycle(delta: Int) -> WindowID {
        guard !windowIDs.isEmpty else { return activeWindowID }
        let current = activeIndex
        let next = ((current + delta) % windowIDs.count + windowIDs.count) % windowIDs.count
        activeWindowID = windowIDs[next]
        return activeWindowID
    }

    public mutating func push(_ windowID: WindowID, makeActive: Bool) {
        if !windowIDs.contains(windowID) {
            windowIDs.append(windowID)
        }
        if makeActive || windowIDs.count == 1 {
            activeWindowID = windowID
        }
    }

    /// Removes `windowID` and returns `true` if the slot still contains at least one window.
    @discardableResult
    public mutating func remove(_ windowID: WindowID) -> Bool {
        windowIDs.removeAll { $0 == windowID }
        guard !windowIDs.isEmpty else {
            isManuallyStacked = false
            return false
        }
        if !windowIDs.contains(activeWindowID), let fallback = windowIDs.last {
            activeWindowID = fallback
        }
        if windowIDs.count <= 1 {
            isManuallyStacked = false
        }
        return true
    }
}

/// Proportional split weights stored per display.
public struct SplitWeights: Codable, Equatable, Sendable {
    public var columnWeights: [Double]
    public var rowWeights: [Double]
    public var sideMainRatio: Double
    public var sideStackWeights: [Double]

    public init(
        columnWeights: [Double] = [],
        rowWeights: [Double] = [],
        sideMainRatio: Double = 0.58,
        sideStackWeights: [Double] = []
    ) {
        self.columnWeights = columnWeights
        self.rowWeights = rowWeights
        self.sideMainRatio = sideMainRatio
        self.sideStackWeights = sideStackWeights
    }

    public static func normalized(_ stored: [Double], count: Int) -> [Double] {
        guard count > 0 else { return [] }
        if stored.count == count, stored.allSatisfy({ $0 > 0.05 }) {
            return stored
        }
        return Array(repeating: 1.0, count: count)
    }
}

/// Stack indicator metadata attached to tiled windows when a slot contains multiple windows.
public struct TileStackBadge: Equatable, Sendable {
    public var slotIndex: Int
    public var activeIndex: Int
    public var totalCount: Int
    public var windowIDs: [WindowID]

    public init(slotIndex: Int, activeIndex: Int, totalCount: Int, windowIDs: [WindowID]) {
        self.slotIndex = slotIndex
        self.activeIndex = activeIndex
        self.totalCount = totalCount
        self.windowIDs = windowIDs
    }
}

/// Global tiling spacing and constraint behavior.
public struct TilingConfig: Codable, Equatable, Sendable {
    public var outerPadding: Double
    public var windowGap: Double
    public var sideMainRatio: Double
    public var respectMinimumSizes: Bool
    public var defaultMaxTiles: Int
    public var fullScreenBehavior: FullScreenBehavior
    public var newWindowPlacement: NewWindowPlacement

    public init(
        outerPadding: Double = 10,
        windowGap: Double = 10,
        sideMainRatio: Double = 0.58,
        respectMinimumSizes: Bool = true,
        defaultMaxTiles: Int = 3,
        fullScreenBehavior: FullScreenBehavior = .stack,
        newWindowPlacement: NewWindowPlacement = .mainTile
    ) {
        self.outerPadding = outerPadding
        self.windowGap = windowGap
        self.sideMainRatio = sideMainRatio
        self.respectMinimumSizes = respectMinimumSizes
        self.defaultMaxTiles = min(5, max(1, defaultMaxTiles))
        self.fullScreenBehavior = fullScreenBehavior
        self.newWindowPlacement = newWindowPlacement
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.outerPadding = try container.decodeIfPresent(Double.self, forKey: .outerPadding) ?? 10
        self.windowGap = try container.decodeIfPresent(Double.self, forKey: .windowGap) ?? 10
        self.sideMainRatio = try container.decodeIfPresent(Double.self, forKey: .sideMainRatio) ?? 0.58
        self.respectMinimumSizes = try container.decodeIfPresent(Bool.self, forKey: .respectMinimumSizes) ?? true
        let decodedMax = try container.decodeIfPresent(Int.self, forKey: .defaultMaxTiles) ?? 3
        self.defaultMaxTiles = min(5, max(1, decodedMax))
        self.fullScreenBehavior = try container.decodeIfPresent(FullScreenBehavior.self, forKey: .fullScreenBehavior) ?? .stack
        self.newWindowPlacement = try container.decodeIfPresent(NewWindowPlacement.self, forKey: .newWindowPlacement) ?? .mainTile
    }
}

/// Snapshot of a window inspected through Accessibility and CGWindowList.
public struct ManagedWindow: Equatable, Identifiable, Sendable {
    public var id: WindowID
    public var pid: Int32
    public var bundleID: String?
    public var appName: String
    public var title: String
    public var frame: Rect
    public var displayID: DisplayID
    public var role: String
    public var subrole: String?
    public var isResizable: Bool
    public var isMinimized: Bool
    public var isFullScreen: Bool
    public var knownMinSize: Size?

    public init(
        id: WindowID,
        pid: Int32,
        bundleID: String? = nil,
        appName: String,
        title: String,
        frame: Rect,
        displayID: DisplayID,
        role: String = "AXWindow",
        subrole: String? = "AXStandardWindow",
        isResizable: Bool = true,
        isMinimized: Bool = false,
        isFullScreen: Bool = false,
        knownMinSize: Size? = nil
    ) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.frame = frame
        self.displayID = displayID
        self.role = role
        self.subrole = subrole
        self.isResizable = isResizable
        self.isMinimized = isMinimized
        self.isFullScreen = isFullScreen
        self.knownMinSize = knownMinSize
    }
}

/// Output of a layout pass on a single display.
public struct LayoutResult: Equatable, Sendable {
    public var frames: [WindowID: Rect]
    public var tileFrames: [Rect]
    public var centeredFloatWindowIDs: [WindowID]
    public var overflowWindowIDs: [WindowID]
    public var stackBadges: [WindowID: TileStackBadge]

    public init(
        frames: [WindowID: Rect] = [:],
        tileFrames: [Rect] = [],
        centeredFloatWindowIDs: [WindowID] = [],
        overflowWindowIDs: [WindowID] = [],
        stackBadges: [WindowID: TileStackBadge] = [:]
    ) {
        self.frames = frames
        self.tileFrames = tileFrames
        self.centeredFloatWindowIDs = centeredFloatWindowIDs
        self.overflowWindowIDs = overflowWindowIDs
        self.stackBadges = stackBadges
    }
}
