import AppKit
import Foundation

/// Caches 1x/HiDPI application icons by bundle identifier or PID for Hover Bar and Overview cards.
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()

    private var cache: [String: NSImage] = [:]

    private init() {}

    func icon(pid: Int32, bundleID: String?) -> NSImage {
        let key = bundleID ?? "pid-\(pid)"
        if let existing = cache[key] {
            return existing
        }

        let resolved: NSImage = {
            if let appIcon = NSRunningApplication(processIdentifier: pid)?.icon {
                return appIcon
            }
            if let bundleID,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
            return NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil) ?? NSImage()
        }()

        resolved.size = NSSize(width: 24, height: 24)
        cache[key] = resolved
        return resolved
    }
}
