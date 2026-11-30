import AppKit
import ApplicationServices
import Foundation
import LatticeCore

/// Safe MainActor wrapper around public macOS Accessibility (AXUIElement) APIs.
@MainActor
public final class AccessibilityClient {
    private let messagingTimeoutSeconds: Float = 0.5

    public init() {}

    public func applicationElement(pid: Int32) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, messagingTimeoutSeconds)
        return element
    }

    public func windows(for appElement: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value)
        guard err == .success, let list = value as? [AXUIElement] else {
            return []
        }
        for window in list {
            AXUIElementSetMessagingTimeout(window, messagingTimeoutSeconds)
        }
        return list
    }

    public func focusedWindowElement() -> (pid: Int32, element: AXUIElement)? {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = frontApp.processIdentifier
        let appElement = applicationElement(pid: pid)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value)
        guard err == .success, let raw = value else { return nil }
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeDowncast(raw, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, messagingTimeoutSeconds)
        return (pid, element)
    }

    public func stringAttribute(_ attribute: String, on element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    public func boolAttribute(_ attribute: String, on element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        if let boolVal = value as? Bool {
            return boolVal
        }
        if let numVal = value as? NSNumber {
            return numVal.boolValue
        }
        return nil
    }

    public func isAttributeSettable(_ attribute: String, on element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        let err = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        return err == .success && settable.boolValue
    }

    public func frame(of element: AXUIElement) -> Rect? {
        guard let pos = pointAttribute(kAXPositionAttribute, on: element),
              let size = sizeAttribute(kAXSizeAttribute, on: element)
        else {
            return nil
        }
        return Rect(origin: pos, size: size)
    }

    /// Applies `target` frame to `element` using a size -> position -> size pass,
    /// temporarily disabling AXEnhancedUserInterface for Electron/Chromium compatibility.
    /// Returns the observed post-mutation frame.
    @discardableResult
    public func setFrame(_ target: Rect, for element: AXUIElement, appElement: AXUIElement?) -> Rect? {
        let enhancedAttr = "AXEnhancedUserInterface"
        let wasEnhanced: Bool = {
            guard let appElement else { return false }
            return boolAttribute(enhancedAttr, on: appElement) ?? false
        }()

        if wasEnhanced, let appElement {
            AXUIElementSetAttributeValue(appElement, enhancedAttr as CFString, kCFBooleanFalse)
        }
        defer {
            if wasEnhanced, let appElement {
                AXUIElementSetAttributeValue(appElement, enhancedAttr as CFString, kCFBooleanTrue)
            }
        }

        _ = setSize(target.size, on: element)
        _ = setPoint(target.origin, on: element)
        _ = setSize(target.size, on: element)

        return frame(of: element)
    }

    /// Reads and toggles `AXEnhancedUserInterface`, returning `true` when it was previously enabled.
    @discardableResult
    public func setEnhancedUserInterface(_ enabled: Bool, for appElement: AXUIElement) -> Bool {
        let enhancedAttr = "AXEnhancedUserInterface"
        let wasEnabled = boolAttribute(enhancedAttr, on: appElement) ?? false
        if wasEnabled != enabled {
            AXUIElementSetAttributeValue(
                appElement,
                enhancedAttr as CFString,
                enabled ? kCFBooleanTrue : kCFBooleanFalse
            )
        }
        return wasEnabled
    }

    /// Low-latency 1–2 IPC frame update for live divider dragging (no post-write frame readback).
    public func setFrameFast(_ target: Rect, for element: AXUIElement, previousFrame: Rect?) {
        let posChanged = previousFrame.map {
            abs($0.x - target.x) > 0.5 || abs($0.y - target.y) > 0.5
        } ?? true
        let sizeChanged = previousFrame.map {
            abs($0.width - target.width) > 0.5 || abs($0.height - target.height) > 0.5
        } ?? true
        let isShrinking = previousFrame.map {
            target.width < $0.width - 0.5 || target.height < $0.height - 0.5
        } ?? false

        if isShrinking {
            if sizeChanged { _ = setSize(target.size, on: element) }
            if posChanged { _ = setPoint(target.origin, on: element) }
        } else {
            if posChanged { _ = setPoint(target.origin, on: element) }
            if sizeChanged { _ = setSize(target.size, on: element) }
        }
    }

    public func raiseOnly(_ element: AXUIElement) {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    public func raiseAndFocus(_ element: AXUIElement, pid: Int32) {
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    private func pointAttribute(_ attribute: String, on element: AXUIElement) -> Point? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let raw = value,
              CFGetTypeID(raw) == AXValueGetTypeID()
        else {
            return nil
        }
        let axValue = unsafeDowncast(raw, to: AXValue.self)
        var point = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
        return Point(x: Double(point.x), y: Double(point.y))
    }

    private func sizeAttribute(_ attribute: String, on element: AXUIElement) -> Size? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let raw = value,
              CFGetTypeID(raw) == AXValueGetTypeID()
        else {
            return nil
        }
        let axValue = unsafeDowncast(raw, to: AXValue.self)
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
        return Size(width: Double(size.width), height: Double(size.height))
    }

    @discardableResult
    private func setPoint(_ point: Point, on element: AXUIElement) -> Bool {
        var cgPoint = CGPoint(x: point.x, y: point.y)
        guard let axValue = AXValueCreate(.cgPoint, &cgPoint) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, axValue) == .success
    }

    @discardableResult
    private func setSize(_ size: Size, on element: AXUIElement) -> Bool {
        var cgSize = CGSize(width: size.width, height: size.height)
        guard let axValue = AXValueCreate(.cgSize, &cgSize) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, axValue) == .success
    }
}
