import AppKit
import ApplicationServices
import Foundation
import Observation

/// Tracks macOS Accessibility permission state and polls until granted.
@MainActor
@Observable
public final class PermissionManager {
    public private(set) var isTrusted: Bool
    public private(set) var statusHint: String?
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
            statusHint = nil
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
            openSystemSettings()
            statusHint = "已向系统请求授权并打开「辅助功能」设置。若列表中 Lattice 已勾选但仍显示等待授权（常见于重编更新后），请先关闭开关再重新开启，或选中后点「-」移除再重新拖入。"
            startPolling()
        } else {
            statusHint = nil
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
        if !isTrusted && statusHint == nil {
            statusHint = "请在「系统设置 -> 隐私与安全性 -> 辅助功能」中开启 Lattice；若此前已勾选但仍未生效，请先关闭再重新勾选或移除重添。"
        }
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
