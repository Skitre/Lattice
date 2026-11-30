import AppKit
import CoreGraphics
import Foundation
import LatticeCore

/// Describes an active physical or virtual display in Accessibility (top-left origin) coordinates.
public struct DisplayInfo: Equatable, Identifiable, Sendable {
    public var id: DisplayID
    public var name: String
    public var frame: Rect
    public var visibleFrame: Rect
    public var isPrimary: Bool
    public var isBuiltIn: Bool
    public var formFactor: ScreenFormFactor

    public init(
        id: DisplayID,
        name: String,
        frame: Rect,
        visibleFrame: Rect,
        isPrimary: Bool,
        isBuiltIn: Bool = false,
        formFactor: ScreenFormFactor? = nil
    ) {
        self.id = id
        self.name = name
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isPrimary = isPrimary
        self.isBuiltIn = isBuiltIn
        self.formFactor = formFactor ?? LayoutEngine.screenFormFactor(for: visibleFrame)
    }

    public var shortBadge: String {
        let base = isBuiltIn ? "内建" : "外接"
        switch formFactor {
        case .standard: return base
        case .ultrawide: return "\(base) · 超宽"
        case .portrait: return "\(base) · 竖屏"
        }
    }
}

/// Utilities for reading NSScreen geometry and converting between AppKit and Accessibility coordinates.
public enum DisplayGeometry {
    /// Converts a rectangle between AppKit (bottom-left origin) and Accessibility/CG (top-left origin)
    /// using the primary display's full height as the reference axis.
    public static func convertYFlip(_ rect: Rect, primaryHeight: Double) -> Rect {
        Rect(
            x: rect.origin.x,
            y: primaryHeight - (rect.origin.y + rect.size.height),
            width: rect.size.width,
            height: rect.size.height
        )
    }

    public static func appKitToAX(_ rect: CGRect, primaryHeight: Double) -> Rect {
        convertYFlip(
            Rect(x: rect.origin.x, y: rect.origin.y, width: rect.size.width, height: rect.size.height),
            primaryHeight: primaryHeight
        )
    }

    public static func axToAppKit(_ rect: Rect, primaryHeight: Double) -> CGRect {
        let flipped = convertYFlip(rect, primaryHeight: primaryHeight)
        return CGRect(x: flipped.x, y: flipped.y, width: flipped.width, height: flipped.height)
    }

    /// Fast, zero-IPC lookup of the primary display height in points for AppKit <-> AX Y-flip conversion.
    @MainActor
    public static func primaryDisplayHeight() -> Double {
        Double(NSScreen.screens.first?.frame.height ?? 0)
    }

    @MainActor
    public static func currentDisplays() -> (displays: [DisplayInfo], primaryHeight: Double) {
        let screens = NSScreen.screens
        guard let primary = screens.first else {
            return ([], 0)
        }

        let primaryHeight = Double(primary.frame.height)
        let primaryID = displayID(for: primary)
        let menubars = queryMenuBarRects()

        let infos: [DisplayInfo] = screens.compactMap { screen in
            guard let id = displayID(for: screen) else { return nil }
            let axFrame = appKitToAX(screen.frame, primaryHeight: primaryHeight)
            var axVisible = appKitToAX(screen.visibleFrame, primaryHeight: primaryHeight)

            // Some secondary displays omit the top menu bar height in NSScreen.visibleFrame.
            if abs(axVisible.minY - axFrame.minY) < 1.0,
               let bar = menubars.first(where: {
                   abs($0.minY - axFrame.minY) <= 2.0
                       && min($0.maxX, axFrame.maxX) - max($0.minX, axFrame.minX) > 100
               })
            {
                let inset = min(bar.height, max(0, axVisible.height - 100))
                axVisible.y += inset
                axVisible.height = max(1, axVisible.height - inset)
            }

            return DisplayInfo(
                id: id,
                name: screen.localizedName,
                frame: axFrame,
                visibleFrame: axVisible,
                isPrimary: id == primaryID,
                isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                formFactor: LayoutEngine.screenFormFactor(for: axVisible)
            )
        }

        return (infos, primaryHeight)
    }

    private static func queryMenuBarRects() -> [Rect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var rects: [Rect] = []
        for dict in list {
            guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 24,
                  let owner = dict[kCGWindowOwnerName as String] as? String, owner == "Window Server",
                  let name = dict[kCGWindowName as String] as? String, name == "Menubar",
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict)
            else {
                continue
            }
            rects.append(
                Rect(
                    x: Double(cgRect.origin.x),
                    y: Double(cgRect.origin.y),
                    width: Double(cgRect.size.width),
                    height: Double(cgRect.size.height)
                )
            )
        }
        return rects
    }

    @MainActor
    private static func displayID(for screen: NSScreen) -> DisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (screen.deviceDescription[key] as? NSNumber)?.uint32Value
    }
}
