import AppKit
import ApplicationServices
import Foundation
import Observation

/// Tracks macOS Accessibility permission state and polls until granted.
@MainActor
@Observable
public final class PermissionManager {
    public private(set) var isTrusted: Bool
    public var onBecameTrusted: (@MainActor () -> Void)?

    private let trustChecker: @MainActor () -> Bool
    private var pollTimer: Timer?

    public init(trustChecker: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() }) {
        self.trustChecker = trustChecker
        self.isTrusted = trustChecker()
        if !self.isTrusted {
            startPolling()
        }
    }

    public func refresh() {
        let nowTrusted = trustChecker()
        let previous = isTrusted
        isTrusted = nowTrusted

        if nowTrusted {
            stopPolling()
            if !previous {
                onBecameTrusted?()
            }
        } else if pollTimer == nil {
            startPolling()
        }
    }

    public func requestAccess() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        isTrusted = trusted
        if !trusted {
            startPolling()
        } else {
            stopPolling()
            onBecameTrusted?()
        }
    }

    public var appBundleURL: URL {
        Bundle.main.bundleURL
    }

    public func openSystemSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
        startPolling()
    }

    public func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([appBundleURL])
    }

    public func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    public func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}
