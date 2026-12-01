import Foundation
import LatticeCore
import LatticeSystem

/// Window entry displayed inside a Stack Hover Bar or the per-tile Overview Panel.
public struct OverviewWindowItem: Equatable, Identifiable, Sendable {
    public var id: WindowID
    public var pid: Int32
    public var bundleID: String?
    public var appName: String
    public var title: String
    public var isActiveInSlot: Bool
    public var isFocused: Bool
    public var displayID: DisplayID
    public var slotIndex: Int

    public init(
        id: WindowID,
        pid: Int32,
        bundleID: String?,
        appName: String,
        title: String,
        isActiveInSlot: Bool,
        isFocused: Bool,
        displayID: DisplayID,
        slotIndex: Int
    ) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.isActiveInSlot = isActiveInSlot
        self.isFocused = isFocused
        self.displayID = displayID
        self.slotIndex = slotIndex
    }
}

/// Interactive top pill/dropdown metadata for a single multi-window stacked tile slot.
public struct StackedTileOverlayItem: Equatable, Identifiable, Sendable {
    public var id: String { "\(displayID)-\(slotIndex)" }
    public var displayID: DisplayID
    public var slotIndex: Int
    public var tileFrameAX: Rect
    public var tileFrameAppKit: Rect
    public var activeWindowID: WindowID
    public var activeIndex: Int
    public var isFocusedTile: Bool
    public var canUnstack: Bool
    public var windows: [OverviewWindowItem]

    public init(
        displayID: DisplayID,
        slotIndex: Int,
        tileFrameAX: Rect,
        tileFrameAppKit: Rect,
        activeWindowID: WindowID,
        activeIndex: Int,
        isFocusedTile: Bool,
        canUnstack: Bool,
        windows: [OverviewWindowItem]
    ) {
        self.displayID = displayID
        self.slotIndex = slotIndex
        self.tileFrameAX = tileFrameAX
        self.tileFrameAppKit = tileFrameAppKit
        self.activeWindowID = activeWindowID
        self.activeIndex = activeIndex
        self.isFocusedTile = isFocusedTile
        self.canUnstack = canUnstack
        self.windows = windows
    }
}

/// Spatial tile slot containing one or more windows grouped together in the Overview Panel.
public struct OverviewTileGroup: Equatable, Identifiable, Sendable {
    public var id: String { "\(displayID)-\(slotIndex)" }
    public var displayID: DisplayID
    public var slotIndex: Int
    public var normalizedRect: Rect
    public var isManuallyStacked: Bool
    public var isZoomed: Bool
    public var activeWindowID: WindowID
    public var windows: [OverviewWindowItem]

    public init(
        displayID: DisplayID,
        slotIndex: Int,
        normalizedRect: Rect,
        isManuallyStacked: Bool,
        isZoomed: Bool,
        activeWindowID: WindowID,
        windows: [OverviewWindowItem]
    ) {
        self.displayID = displayID
        self.slotIndex = slotIndex
        self.normalizedRect = normalizedRect
        self.isManuallyStacked = isManuallyStacked
        self.isZoomed = isZoomed
        self.activeWindowID = activeWindowID
        self.windows = windows
    }
}

/// Per-display section inside the Overview Panel, grouping tiles and un-tiled/floating windows.
public struct OverviewDisplaySection: Equatable, Identifiable, Sendable {
    public var id: DisplayID { display.id }
    public var display: DisplayInfo
    public var layoutMode: LayoutMode
    public var maxTiles: Int
    public var isEnabled: Bool
    public var isActiveDisplay: Bool
    public var tiles: [OverviewTileGroup]
    public var floatingWindows: [OverviewWindowItem]

    public init(
        display: DisplayInfo,
        layoutMode: LayoutMode,
        maxTiles: Int,
        isEnabled: Bool,
        isActiveDisplay: Bool,
        tiles: [OverviewTileGroup],
        floatingWindows: [OverviewWindowItem]
    ) {
        self.display = display
        self.layoutMode = layoutMode
        self.maxTiles = maxTiles
        self.isEnabled = isEnabled
        self.isActiveDisplay = isActiveDisplay
        self.tiles = tiles
        self.floatingWindows = floatingWindows
    }
}

/// Interactive internal divider grab handle rendered in the gap between adjacent tiled slots.
public struct DividerOverlayItem: Equatable, Identifiable, Sendable {
    public var id: String { divider.id }
    public var divider: TileDivider
    public var frameAppKit: Rect

    public init(divider: TileDivider, frameAppKit: Rect) {
        self.divider = divider
        self.frameAppKit = frameAppKit
    }
}

/// Lightweight 120Hz preview payload rendered while dragging an internal divider (zero live AX writes).
public struct DividerDragPreview: Equatable, Sendable {
    public var dividerRectAppKit: Rect
    public var displayFrameAppKit: Rect
    public var tileRectsAppKit: [Rect]
    public var highlightedSlotIndices: Set<Int>
    public var ratioLabel: String?

    public init(
        dividerRectAppKit: Rect,
        displayFrameAppKit: Rect,
        tileRectsAppKit: [Rect],
        highlightedSlotIndices: Set<Int>,
        ratioLabel: String? = nil
    ) {
        self.dividerRectAppKit = dividerRectAppKit
        self.displayFrameAppKit = displayFrameAppKit
        self.tileRectsAppKit = tileRectsAppKit
        self.highlightedSlotIndices = highlightedSlotIndices
        self.ratioLabel = ratioLabel
    }
}

/// Immutable snapshot driving the built-in Per-Display x Per-Tile Overview Panel.
public struct OverviewSnapshot: Equatable, Sendable {
    public var displays: [OverviewDisplaySection]
    public var focusedWindowID: WindowID?
    public var activeDisplayID: DisplayID?

    public init(
        displays: [OverviewDisplaySection],
        focusedWindowID: WindowID?,
        activeDisplayID: DisplayID?
    ) {
        self.displays = displays
        self.focusedWindowID = focusedWindowID
        self.activeDisplayID = activeDisplayID
    }
}
