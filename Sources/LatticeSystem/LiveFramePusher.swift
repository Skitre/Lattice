import ApplicationServices
import Foundation
import LatticeCore

/// Target frame update dispatched asynchronously per target PID during live divider resizing.
public struct LiveFrameUpdate: @unchecked Sendable {
    public let windowID: WindowID
    public let pid: Int32
    public let element: AXUIElement
    public let appElement: AXUIElement?
    public let targetFrame: Rect
    public let previousFrame: Rect?
    public let isPriorityForeground: Bool

    public init(
        windowID: WindowID,
        pid: Int32,
        element: AXUIElement,
        appElement: AXUIElement?,
        targetFrame: Rect,
        previousFrame: Rect?,
        isPriorityForeground: Bool
    ) {
        self.windowID = windowID
        self.pid = pid
        self.element = element
        self.appElement = appElement
        self.targetFrame = targetFrame
        self.previousFrame = previousFrame
        self.isPriorityForeground = isPriorityForeground
    }
}

/// Pushes AX frame updates in parallel across per-PID `.userInteractive` serial queues with latest-frame coalescing.
public final class LiveFramePusher: @unchecked Sendable {
    private final class PIDWorker: @unchecked Sendable {
        let pid: Int32
        let queue: DispatchQueue
        var pending: [WindowID: LiveFrameUpdate] = [:]
        var isScheduled = false
        var didCheckEnhancedUI = false
        var suppressedAppElement: AXUIElement?

        init(pid: Int32) {
            self.pid = pid
            self.queue = DispatchQueue(label: "dev.lattice.live-resize.\(pid)", qos: .userInteractive)
        }
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var pidWorkers: [Int32: PIDWorker] = [:]

    public init() {}

    public func beginSession() {
        lock.lock()
        generation &+= 1
        for worker in pidWorkers.values {
            worker.pending.removeAll()
        }
        lock.unlock()
    }

    public func push(updates: [LiveFrameUpdate]) {
        guard !updates.isEmpty else { return }

        var workersToSchedule: [(worker: PIDWorker, gen: UInt64)] = []

        lock.lock()
        let currentGen = generation
        for update in updates {
            let worker: PIDWorker
            if let existing = pidWorkers[update.pid] {
                worker = existing
            } else {
                worker = PIDWorker(pid: update.pid)
                pidWorkers[update.pid] = worker
            }
            worker.pending[update.windowID] = update
            if !worker.isScheduled {
                worker.isScheduled = true
                workersToSchedule.append((worker, currentGen))
            }
        }
        lock.unlock()

        for (worker, gen) in workersToSchedule {
            worker.queue.async { [weak self] in
                self?.drainWorker(worker, sessionGen: gen)
            }
        }
    }

    public func endSessionAndWait(timeout: TimeInterval = 0.08) {
        lock.lock()
        generation &+= 1
        let activeWorkers = pidWorkers.values.filter { worker in
            worker.pending.removeAll()
            return worker.isScheduled || worker.didCheckEnhancedUI || worker.suppressedAppElement != nil
        }
        lock.unlock()

        guard !activeWorkers.isEmpty else { return }

        let group = DispatchGroup()
        for worker in activeWorkers {
            group.enter()
            worker.queue.async { [weak self] in
                self?.lock.lock()
                let appEl = worker.suppressedAppElement
                worker.suppressedAppElement = nil
                worker.didCheckEnhancedUI = false
                self?.lock.unlock()

                if let appEl {
                    AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                }
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + timeout)
    }

    private func drainWorker(_ worker: PIDWorker, sessionGen: UInt64) {
        while true {
            lock.lock()
            guard generation == sessionGen else {
                worker.pending.removeAll()
                worker.isScheduled = false
                lock.unlock()
                return
            }

            if worker.pending.isEmpty {
                worker.isScheduled = false
                lock.unlock()
                return
            }

            let batch = worker.pending.values.sorted { lhs, rhs in
                if lhs.isPriorityForeground != rhs.isPriorityForeground {
                    return lhs.isPriorityForeground && !rhs.isPriorityForeground
                }
                return lhs.windowID < rhs.windowID
            }
            worker.pending.removeAll(keepingCapacity: true)
            let needEnhancedCheck = !worker.didCheckEnhancedUI
            if needEnhancedCheck {
                worker.didCheckEnhancedUI = true
            }
            lock.unlock()

            if needEnhancedCheck, let appEl = batch.first(where: { $0.appElement != nil })?.appElement {
                if readBoolAttribute("AXEnhancedUserInterface", on: appEl) {
                    AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
                    lock.lock()
                    if generation == sessionGen {
                        worker.suppressedAppElement = appEl
                    } else {
                        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                    }
                    lock.unlock()
                }
            }

            for item in batch {
                lock.lock()
                let stillValid = (generation == sessionGen)
                lock.unlock()
                if !stillValid { return }

                applyFastFrame(item.targetFrame, element: item.element, previous: item.previousFrame)
            }
        }
    }

    private func readBoolAttribute(_ attribute: String, on element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return false
        }
        if let boolVal = value as? Bool { return boolVal }
        if let numVal = value as? NSNumber { return numVal.boolValue }
        return false
    }

    private func applyFastFrame(_ target: Rect, element: AXUIElement, previous: Rect?) {
        let posChanged = previous.map {
            abs($0.x - target.x) > 0.5 || abs($0.y - target.y) > 0.5
        } ?? true
        let sizeChanged = previous.map {
            abs($0.width - target.width) > 0.5 || abs($0.height - target.height) > 0.5
        } ?? true
        let isShrinking = previous.map {
            target.width < $0.width - 0.5 || target.height < $0.height - 0.5
        } ?? false

        if isShrinking {
            if sizeChanged { setSize(target.size, on: element) }
            if posChanged { setPoint(target.origin, on: element) }
        } else {
            if posChanged { setPoint(target.origin, on: element) }
            if sizeChanged { setSize(target.size, on: element) }
        }
    }

    private func setPoint(_ point: Point, on element: AXUIElement) {
        var cgPoint = CGPoint(x: point.x, y: point.y)
        guard let axValue = AXValueCreate(.cgPoint, &cgPoint) else { return }
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, axValue)
    }

    private func setSize(_ size: Size, on element: AXUIElement) {
        var cgSize = CGSize(width: size.width, height: size.height)
        guard let axValue = AXValueCreate(.cgSize, &cgSize) else { return }
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, axValue)
    }
}
