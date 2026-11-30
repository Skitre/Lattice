import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import LatticeCore

/// Combined snapshot of live on-screen windows, all-Space live IDs, and their AXUIElement handles.
public struct WindowSnapshot {
    public var windows: [ManagedWindow]
    public var allLiveWindowIDs: Set<WindowID>
    public var elements: [WindowID: AXUIElement]
    public var appElements: [Int32: AXUIElement]
    public var displays: [DisplayInfo]
    public var primaryHeight: Double

    public init(
        windows: [ManagedWindow],
        allLiveWindowIDs: Set<WindowID> = [],
        elements: [WindowID: AXUIElement],
        appElements: [Int32: AXUIElement],
        displays: [DisplayInfo],
        primaryHeight: Double
    ) {
        self.windows = windows
        self.allLiveWindowIDs = allLiveWindowIDs
        self.elements = elements
        self.appElements = appElements
        self.displays = displays
        self.primaryHeight = primaryHeight
    }
}

/// Enumerates visible current-Space windows using CGWindowList + AXUIElement frame matching (no private APIs).
@MainActor
public final class WindowEnumerator {
    private struct CGWindowEntry {
        let id: WindowID
        let pid: Int32
        let frame: Rect
        let zOrder: Int
        let title: String?
    }

    private let accessibility: AccessibilityClient

    public init(accessibility: AccessibilityClient) {
        self.accessibility = accessibility
    }

    public func captureSnapshot(knownMinSizes: MinimumSizeCache) -> WindowSnapshot {
        let (displays, primaryHeight) = DisplayGeometry.currentDisplays()
        guard !displays.isEmpty else {
            return WindowSnapshot(
                windows: [],
                elements: [:],
                appElements: [:],
                displays: [],
                primaryHeight: 0
            )
        }

        let cgEntries = queryOnScreenCGWindows()
        let allLiveIDs = queryAllSpaceLiveWindowIDs()
        var entriesByPID: [Int32: [CGWindowEntry]] = [:]
        for entry in cgEntries {
            entriesByPID[entry.pid, default: []].append(entry)
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        var managed: [(zOrder: Int, window: ManagedWindow)] = []
        var elementMap: [WindowID: AXUIElement] = [:]
        var appElementMap: [Int32: AXUIElement] = [:]

        for (pid, pidEntries) in entriesByPID {
            guard pid != selfPID else { continue }
            guard let runningApp = NSRunningApplication(processIdentifier: pid),
                  runningApp.activationPolicy == .regular
            else {
                continue
            }

            let bundleID = runningApp.bundleIdentifier
            let appName = runningApp.localizedName ?? bundleID ?? "App \(pid)"
            let appElement = accessibility.applicationElement(pid: pid)
            appElementMap[pid] = appElement

            let axWindows = prioritizedAXWindows(for: appElement)
            var usedCGIDs: Set<WindowID> = []

            for axWindow in axWindows {
                guard let axFrame = accessibility.frame(of: axWindow) else { continue }
                let title = accessibility.stringAttribute(kAXTitleAttribute, on: axWindow) ?? ""
                guard let matched = bestCGMatch(
                    for: axFrame,
                    axTitle: title,
                    among: pidEntries,
                    excluding: usedCGIDs
                ) else {
                    // Window is likely on another Space or invisible; skip tiling it.
                    continue
                }

                usedCGIDs.insert(matched.id)

                let role = accessibility.stringAttribute(kAXRoleAttribute, on: axWindow) ?? "AXWindow"
                let subrole = accessibility.stringAttribute(kAXSubroleAttribute, on: axWindow)
                let isMinimized = accessibility.boolAttribute(kAXMinimizedAttribute, on: axWindow) ?? false
                let isFullScreen = accessibility.boolAttribute("AXFullScreen", on: axWindow) ?? false
                let isSizeSettable = accessibility.isAttributeSettable(kAXSizeAttribute, on: axWindow)
                let isPosSettable = accessibility.isAttributeSettable(kAXPositionAttribute, on: axWindow)
                let displayID = resolveDisplayID(for: axFrame, displays: displays)

                let window = ManagedWindow(
                    id: matched.id,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    title: title,
                    frame: axFrame,
                    displayID: displayID,
                    role: role,
                    subrole: subrole,
                    isResizable: isSizeSettable && isPosSettable,
                    isMinimized: isMinimized,
                    isFullScreen: isFullScreen,
                    knownMinSize: knownMinSizes.minSize(for: bundleID)
                )

                managed.append((matched.zOrder, window))
                elementMap[matched.id] = axWindow
            }
        }

        managed.sort { $0.zOrder < $1.zOrder }

        return WindowSnapshot(
            windows: managed.map(\.window),
            allLiveWindowIDs: allLiveIDs,
            elements: elementMap,
            appElements: appElementMap,
            displays: displays,
            primaryHeight: primaryHeight
        )
    }

    public func liveFrame(of windowID: WindowID, in snapshot: WindowSnapshot) -> Rect? {
        guard let element = snapshot.elements[windowID] else { return nil }
        return accessibility.frame(of: element)
    }

    public func focusedWindowID(in snapshot: WindowSnapshot) -> WindowID? {
        guard let (pid, focusedAX) = accessibility.focusedWindowElement(),
              let focusedFrame = accessibility.frame(of: focusedAX)
        else {
            return nil
        }

        // First match by CFEqual on AXUIElement, then fallback to frame proximity for the same PID.
        for window in snapshot.windows where window.pid == pid {
            if let candidate = snapshot.elements[window.id], CFEqual(candidate, focusedAX) {
                return window.id
            }
        }

        let samePID = snapshot.windows.filter { $0.pid == pid }
        return samePID.min(by: {
            frameDistance($0.frame, focusedFrame) < frameDistance($1.frame, focusedFrame)
        }).flatMap {
            frameDistance($0.frame, focusedFrame) <= 8.0 ? $0.id : nil
        }
    }

    private func queryOnScreenCGWindows() -> [CGWindowEntry] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var entries: [CGWindowEntry] = []
        entries.reserveCapacity(rawList.count)

        for (index, dict) in rawList.enumerated() {
            guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
                  let windowNumber = dict[kCGWindowNumber as String] as? UInt32,
                  let pid = dict[kCGWindowOwnerPID as String] as? Int32,
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict)
            else {
                continue
            }

            let rect = Rect(
                x: Double(cgRect.origin.x),
                y: Double(cgRect.origin.y),
                width: Double(cgRect.size.width),
                height: Double(cgRect.size.height)
            )
            let cgTitle = (dict[kCGWindowName as String] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            entries.append(
                CGWindowEntry(
                    id: windowNumber,
                    pid: pid,
                    frame: rect,
                    zOrder: index,
                    title: (cgTitle?.isEmpty ?? true) ? nil : cgTitle
                )
            )
        }

        return entries
    }

    private func queryAllSpaceLiveWindowIDs() -> Set<WindowID> {
        guard let rawList = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var ids: Set<WindowID> = []
        ids.reserveCapacity(rawList.count)
        for dict in rawList {
            if let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
               let windowNumber = dict[kCGWindowNumber as String] as? UInt32
            {
                ids.insert(windowNumber)
            }
        }
        return ids
    }

    private func prioritizedAXWindows(for appElement: AXUIElement) -> [AXUIElement] {
        let windows = accessibility.windows(for: appElement)
        guard windows.count > 1 else { return windows }

        let focused = copyWindowAttribute(kAXFocusedWindowAttribute, on: appElement)
        let main = copyWindowAttribute(kAXMainWindowAttribute, on: appElement)
        guard focused != nil || main != nil else { return windows }

        var prioritized: [AXUIElement] = []
        prioritized.reserveCapacity(windows.count)
        var remaining: [AXUIElement] = []
        remaining.reserveCapacity(windows.count)

        for win in windows {
            if let focused, CFEqual(win, focused) {
                prioritized.insert(win, at: 0)
            } else if let main, CFEqual(win, main) {
                prioritized.append(win)
            } else {
                remaining.append(win)
            }
        }
        prioritized.append(contentsOf: remaining)
        return prioritized
    }

    private func copyWindowAttribute(_ attribute: String, on appElement: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, attribute as CFString, &value) == .success,
              let raw = value,
              CFGetTypeID(raw) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeDowncast(raw, to: AXUIElement.self)
    }

    private func bestCGMatch(
        for axFrame: Rect,
        axTitle: String,
        among entries: [CGWindowEntry],
        excluding used: Set<WindowID>
    ) -> CGWindowEntry? {
        let tolerance = 6.0
        let trimmedAXTitle = axTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var best: CGWindowEntry?
        var bestScore = Double.greatestFiniteMagnitude
        var bestTitleMatched = false

        let unused = entries.filter { !used.contains($0.id) }
        for entry in unused {
            let dx = abs(entry.frame.x - axFrame.x)
            let dy = abs(entry.frame.y - axFrame.y)
            let dw = abs(entry.frame.width - axFrame.width)
            let dh = abs(entry.frame.height - axFrame.height)

            if dx <= tolerance && dy <= tolerance && dw <= tolerance && dh <= tolerance {
                let score = dx + dy + dw + dh
                let titleMatched = !trimmedAXTitle.isEmpty && entry.title == trimmedAXTitle
                let isBetter: Bool = {
                    if best == nil { return true }
                    if titleMatched != bestTitleMatched && abs(score - bestScore) <= 4.0 {
                        return titleMatched
                    }
                    return score < bestScore - 0.01
                }()
                if isBetter {
                    bestScore = score
                    bestTitleMatched = titleMatched
                    best = entry
                }
            }
        }
        if let best {
            return best
        }

        // Fallback when CGWindowList lags 1 frame behind an AX cross-display jump.
        var sizeBest: CGWindowEntry?
        var sizeBestScore = Double.greatestFiniteMagnitude
        for entry in unused {
            let dw = abs(entry.frame.width - axFrame.width)
            let dh = abs(entry.frame.height - axFrame.height)
            if dw <= 14.0 && dh <= 14.0 {
                let dx = abs(entry.frame.x - axFrame.x)
                let dy = abs(entry.frame.y - axFrame.y)
                let score = dw + dh + 0.05 * (dx + dy)
                if score < sizeBestScore {
                    sizeBestScore = score
                    sizeBest = entry
                }
            }
        }
        if let sizeBest {
            return sizeBest
        }

        if unused.count == 1, axFrame.width >= 60, axFrame.height >= 60 {
            return unused[0]
        }
        return nil
    }

    private func frameDistance(_ a: Rect, _ b: Rect) -> Double {
        abs(a.x - b.x) + abs(a.y - b.y) + abs(a.width - b.width) + abs(a.height - b.height)
    }

    private func resolveDisplayID(for frame: Rect, displays: [DisplayInfo]) -> DisplayID {
        let best = displays.max { lhs, rhs in
            let leftArea = frame.intersection(lhs.frame)?.area ?? 0
            let rightArea = frame.intersection(rhs.frame)?.area ?? 0
            return leftArea < rightArea
        }
        if let best, (frame.intersection(best.frame)?.area ?? 0) > 0 {
            return best.id
        }
        return displays.first(where: \.isPrimary)?.id ?? displays[0].id
    }
}
