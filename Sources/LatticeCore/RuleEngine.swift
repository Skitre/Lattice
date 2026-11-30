import Foundation

/// User-configured rule to exclude specific applications or windows from tiling.
public struct FloatRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var bundleID: String
    public var appName: String
    public var titleContains: String?
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        bundleID: String,
        appName: String,
        titleContains: String? = nil,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.bundleID = bundleID
        self.appName = appName
        self.titleContains = titleContains
        self.isEnabled = isEnabled
    }
}

/// Reason why a window is excluded from tiling.
public enum FloatReason: String, Equatable, Sendable {
    case selfApp
    case systemOverlay
    case nonStandardWindow
    case notResizable
    case minimized
    case fullScreen
    case tooSmallPopup
    case userRule
    case temporaryFloat
}

/// Classification outcome for a candidate window.
public enum WindowClassification: Equatable, Sendable {
    case tileable
    case floating(FloatReason)

    public var isTileable: Bool {
        if case .tileable = self { return true }
        return false
    }
}

/// Evaluates whether windows should be tiled or left floating.
public enum RuleEngine {
    public static let selfBundleID = "dev.lattice.app"

    public static let systemOverlayBundleIDs: Set<String> = [
        "com.apple.Spotlight",
        "com.apple.notificationcenterui",
        "com.apple.controlcenter",
        "com.apple.SystemUIServer",
        "com.apple.screencaptureui",
    ]

    public static func classify(
        _ window: ManagedWindow,
        userRules: [FloatRule],
        tempFloatingIDs: Set<WindowID>
    ) -> WindowClassification {
        if let bundleID = window.bundleID {
            if bundleID == selfBundleID {
                return .floating(.selfApp)
            }
            if systemOverlayBundleIDs.contains(bundleID) {
                return .floating(.systemOverlay)
            }
        }

        if window.role != "AXWindow" {
            return .floating(.nonStandardWindow)
        }
        if let subrole = window.subrole, subrole != "AXStandardWindow" {
            return .floating(.nonStandardWindow)
        }
        if window.isMinimized {
            return .floating(.minimized)
        }
        if window.isFullScreen {
            return .floating(.fullScreen)
        }
        if !window.isResizable {
            return .floating(.notResizable)
        }
        if window.frame.width < 120 || window.frame.height < 100 {
            return .floating(.tooSmallPopup)
        }
        if tempFloatingIDs.contains(window.id) {
            return .floating(.temporaryFloat)
        }

        if let bundleID = window.bundleID {
            for rule in userRules where rule.isEnabled && rule.bundleID == bundleID {
                if let fragment = rule.titleContains?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !fragment.isEmpty
                {
                    if window.title.localizedCaseInsensitiveContains(fragment) {
                        return .floating(.userRule)
                    }
                } else {
                    return .floating(.userRule)
                }
            }
        }

        return .tileable
    }
}
