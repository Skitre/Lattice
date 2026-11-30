import AppKit
import Foundation
import LatticeCore

/// Observes global left-mouse drag/resize gestures and modifier keys for interactive tiling.
@MainActor
public final class MouseMonitor {
    public private(set) var isMouseDown = false
    public private(set) var currentModifiers: NSEvent.ModifierFlags = []

    public var onMouseDown: (@MainActor (Point) -> Void)?
    public var onMouseDragged: (@MainActor (Point, NSEvent.ModifierFlags) -> Void)?
    public var onMouseUp: (@MainActor (Point, NSEvent.ModifierFlags) -> Void)?
    public var onFlagsChanged: (@MainActor (NSEvent.ModifierFlags) -> Void)?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var cachedPrimaryHeight: Double = 0

    public init() {}

    public func start() {
        guard globalMonitor == nil else { return }

        cachedPrimaryHeight = DisplayGeometry.primaryDisplayHeight()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cachedPrimaryHeight = DisplayGeometry.primaryDisplayHeight()
            }
        }

        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp,
            .flagsChanged,
        ]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let typeRaw = event.type.rawValue
            let flagsRaw = event.modifierFlags.rawValue
            let appKitLoc = NSEvent.mouseLocation
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleEvent(typeRaw: typeRaw, flagsRaw: flagsRaw, appKitLocation: appKitLoc)
                }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.handleEvent(typeRaw: typeRaw, flagsRaw: flagsRaw, appKitLocation: appKitLoc)
                    }
                }
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            let typeRaw = event.type.rawValue
            let flagsRaw = event.modifierFlags.rawValue
            let appKitLoc = NSEvent.mouseLocation
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleEvent(typeRaw: typeRaw, flagsRaw: flagsRaw, appKitLocation: appKitLoc)
                }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.handleEvent(typeRaw: typeRaw, flagsRaw: flagsRaw, appKitLocation: appKitLoc)
                    }
                }
            }
            return event
        }
    }

    public func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        isMouseDown = false
    }

    private func handleEvent(typeRaw: UInt, flagsRaw: UInt, appKitLocation: CGPoint) {
        guard let eventType = NSEvent.EventType(rawValue: typeRaw) else { return }
        let flags = NSEvent.ModifierFlags(rawValue: flagsRaw).intersection(.deviceIndependentFlagsMask)
        currentModifiers = flags

        let primaryHeight = cachedPrimaryHeight > 0 ? cachedPrimaryHeight : DisplayGeometry.primaryDisplayHeight()
        let axPoint = Point(
            x: Double(appKitLocation.x),
            y: primaryHeight > 0 ? (primaryHeight - Double(appKitLocation.y)) : Double(appKitLocation.y)
        )

        switch eventType {
        case .leftMouseDown:
            isMouseDown = true
            onMouseDown?(axPoint)
        case .leftMouseDragged:
            if !isMouseDown {
                isMouseDown = true
                onMouseDown?(axPoint)
            }
            onMouseDragged?(axPoint, flags)
        case .leftMouseUp:
            isMouseDown = false
            onMouseUp?(axPoint, flags)
        case .flagsChanged:
            onFlagsChanged?(flags)
        default:
            break
        }
    }
}
