import AppKit
import ApplicationServices
import Foundation

/// High-level window/system events emitted by `WindowObserver`.
public enum SystemEvent: Sendable {
    case windowsChanged
    case focusChanged
    case borderRefreshOnly
    case screensChanged
    case spaceChanged
    case screenLocked
    case screenUnlocked
    case appTerminated(Int32)
}

/// Reads public macOS window-management environment flags (such as Stage Manager state).
public enum SystemEnvironment {
    public static func isStageManagerEnabled() -> Bool {
        UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false
    }
}

/// Listens to NSWorkspace, NSScreen, and per-PID AXObserver notifications with debounce & self-mutation guard.
@MainActor
public final class WindowObserver {
    public var onEvent: (@MainActor (SystemEvent) -> Void)?
    public var isInteractionPaused = false

    private var axObservers: [Int32: AXObserver] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []
    private var screenToken: NSObjectProtocol?
    private var debounceTask: Task<Void, Never>?
    private var borderRefreshTask: Task<Void, Never>?
    private var suppressUntil: Date = .distantPast
    private var isStarted = false

    private static let observedAXNotifications: [String] = [
        kAXWindowCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXFocusedWindowChangedNotification,
        kAXTitleChangedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
    ]

    public init() {}

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        let wsCenter = NSWorkspace.shared.notificationCenter
        let selfPID = ProcessInfo.processInfo.processIdentifier

        workspaceTokens.append(
            wsCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let pid, pid != selfPID {
                        self.ensureObserver(for: pid)
                    }
                    self.onEvent?(.focusChanged)
                }
            }
        )

        workspaceTokens.append(
            wsCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let pid = app?.processIdentifier
                let isRegular = app?.activationPolicy == .regular
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let pid, isRegular, pid != selfPID {
                        self.ensureObserver(for: pid)
                    }
                    self.scheduleWindowsChanged()
                }
            }
        )

        workspaceTokens.append(
            wsCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let pid {
                        self.removeObserver(for: pid)
                        self.onEvent?(.appTerminated(pid))
                    }
                    self.scheduleWindowsChanged()
                }
            }
        )

        workspaceTokens.append(
            wsCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.onEvent?(.spaceChanged)
                    self?.scheduleWindowsChanged()
                }
            }
        )

        workspaceTokens.append(
            wsCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleWindowsChanged()
                }
            }
        )

        workspaceTokens.append(
            wsCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.onEvent?(.screenLocked)
                }
            }
        )

        workspaceTokens.append(
            wsCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.onEvent?(.screenUnlocked)
                }
            }
        )

        let distCenter = DistributedNotificationCenter.default()
        distributedTokens.append(
            distCenter.addObserver(
                forName: NSNotification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.onEvent?(.screenLocked)
                }
            }
        )

        distributedTokens.append(
            distCenter.addObserver(
                forName: NSNotification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.onEvent?(.screenUnlocked)
                }
            }
        )

        screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onEvent?(.screensChanged)
                self?.scheduleWindowsChanged()
            }
        }

        syncObserversWithRunningApps()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        debounceTask?.cancel()
        debounceTask = nil
        borderRefreshTask?.cancel()
        borderRefreshTask = nil

        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            wsCenter.removeObserver(token)
        }
        workspaceTokens.removeAll()

        let distCenter = DistributedNotificationCenter.default()
        for token in distributedTokens {
            distCenter.removeObserver(token)
        }
        distributedTokens.removeAll()

        if let screenToken {
            NotificationCenter.default.removeObserver(screenToken)
            self.screenToken = nil
        }

        for pid in Array(axObservers.keys) {
            removeObserver(for: pid)
        }
    }

    public func syncObserversWithRunningApps() {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let pid = app.processIdentifier
            if pid != selfPID {
                ensureObserver(for: pid)
            }
        }
    }

    /// Suppresses move/resize AX notifications triggered by Lattice's own tiling pass.
    public func suppressSelfMutations(duration: TimeInterval = 0.25) {
        let candidate = Date().addingTimeInterval(duration)
        if candidate > suppressUntil {
            suppressUntil = candidate
        }
    }

    private func ensureObserver(for pid: Int32) {
        guard axObservers[pid] == nil, AXIsProcessTrusted() else { return }

        var observer: AXObserver?
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let result = AXObserverCreate(pid, Self.axCallback, &observer)
        guard result == .success, let observer else { return }

        let appElement = AXUIElementCreateApplication(pid)
        for notification in Self.observedAXNotifications {
            AXObserverAddNotification(observer, appElement, notification as CFString, refcon)
        }

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )
        axObservers[pid] = observer
    }

    private func removeObserver(for pid: Int32) {
        guard let observer = axObservers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )
    }

    private func handleAXNotification(_ notification: String) {
        let isSelfMutationSuppressed = Date() < suppressUntil

        switch notification {
        case kAXFocusedWindowChangedNotification:
            onEvent?(.focusChanged)
        case kAXWindowCreatedNotification:
            guard !isInteractionPaused else { return }
            scheduleWindowsChanged(delayMilliseconds: 15)
        case kAXTitleChangedNotification:
            guard !isInteractionPaused else { return }
            scheduleWindowsChanged(delayMilliseconds: 45)
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard !isInteractionPaused else { return }
            if isSelfMutationSuppressed {
                scheduleBorderRefreshOnly()
            } else {
                scheduleWindowsChanged(delayMilliseconds: 70)
            }
        default:
            guard !isInteractionPaused else { return }
            scheduleWindowsChanged(delayMilliseconds: 70)
        }
    }

    private func scheduleBorderRefreshOnly() {
        borderRefreshTask?.cancel()
        borderRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, let self, !self.isInteractionPaused else { return }
            self.onEvent?(.borderRefreshOnly)
        }
    }

    private func scheduleWindowsChanged(delayMilliseconds: Int = 70) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard !Task.isCancelled, let self else { return }
            self.onEvent?(.windowsChanged)
        }
    }

    private static let axCallback: AXObserverCallback = { _, _, notification, refcon in
        guard let refcon else { return }
        let name = notification as String
        let rawAddress = Int(bitPattern: refcon)
        MainActor.assumeIsolated {
            guard let ptr = UnsafeMutableRawPointer(bitPattern: rawAddress) else { return }
            let owner = Unmanaged<WindowObserver>.fromOpaque(ptr).takeUnretainedValue()
            owner.handleAXNotification(name)
        }
    }
}
