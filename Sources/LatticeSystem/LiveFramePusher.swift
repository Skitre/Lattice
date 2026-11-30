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
    public let initialFrame: Rect?
    public let isPriorityForeground: Bool
    /// Tile slot index used to coordinate per-slot tuck barriers before shrinking foreground windows.
    public let slotKey: Int?
    /// True when restoring a previously tucked background window on drag end (positions before growing).
    public let isTuckRestore: Bool

    public init(
        windowID: WindowID,
        pid: Int32,
        element: AXUIElement,
        appElement: AXUIElement?,
        targetFrame: Rect,
        previousFrame: Rect?,
        isPriorityForeground: Bool,
        slotKey: Int? = nil,
        isTuckRestore: Bool = false
    ) {
        self.windowID = windowID
        self.pid = pid
        self.element = element
        self.appElement = appElement
        self.targetFrame = targetFrame
        self.initialFrame = previousFrame
        self.isPriorityForeground = isPriorityForeground
        self.slotKey = slotKey
        self.isTuckRestore = isTuckRestore
    }
}

/// One-time pre-tuck instruction for a hidden stacked background window during live divider resizing.
public struct LiveTuckUpdate: @unchecked Sendable {
    public let windowID: WindowID
    public let pid: Int32
    public let element: AXUIElement
    public let appElement: AXUIElement?
    public let safeOrigin: Point
    public let targetSize: Size
    public let slotBounds: Rect
    public let anchorRight: Bool
    public let anchorBottom: Bool
    /// Tile slot index for per-slot tuck completion barrier synchronization.
    public let slotKey: Int?

    public init(
        windowID: WindowID,
        pid: Int32,
        element: AXUIElement,
        appElement: AXUIElement?,
        safeOrigin: Point,
        targetSize: Size,
        slotBounds: Rect,
        anchorRight: Bool,
        anchorBottom: Bool,
        slotKey: Int? = nil
    ) {
        self.windowID = windowID
        self.pid = pid
        self.element = element
        self.appElement = appElement
        self.safeOrigin = safeOrigin
        self.targetSize = targetSize
        self.slotBounds = slotBounds
        self.anchorRight = anchorRight
        self.anchorBottom = anchorBottom
        self.slotKey = slotKey
    }
}

/// Lightweight target to raise an active foreground window above restored stacked siblings.
public struct LiveRaiseTarget: @unchecked Sendable {
    public let windowID: WindowID
    public let pid: Int32
    public let element: AXUIElement

    public init(windowID: WindowID, pid: Int32, element: AXUIElement) {
        self.windowID = windowID
        self.pid = pid
        self.element = element
    }
}

/// Abstraction over AXUIElement attribute operations so LiveFramePusher can be deterministically unit-tested.
public protocol LiveFrameBackend: Sendable {
    func readEnhancedUI(on appElement: AXUIElement) -> Bool
    func setEnhancedUI(_ enabled: Bool, on appElement: AXUIElement)
    func setPosition(_ point: Point, on element: AXUIElement, windowID: WindowID)
    func setSize(_ size: Size, on element: AXUIElement, windowID: WindowID)
    func readSize(on element: AXUIElement, windowID: WindowID) -> Size?
    func raiseWindow(on element: AXUIElement, windowID: WindowID)
}

public extension LiveFrameBackend {
    func raiseWindow(on element: AXUIElement, windowID: WindowID) {}
}

public struct AXLiveFrameBackend: LiveFrameBackend {
    public init() {}

    public func readEnhancedUI(on appElement: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, &value) == .success else {
            return false
        }
        if let boolVal = value as? Bool { return boolVal }
        if let numVal = value as? NSNumber { return numVal.boolValue }
        return false
    }

    public func setEnhancedUI(_ enabled: Bool, on appElement: AXUIElement) {
        AXUIElementSetAttributeValue(
            appElement,
            "AXEnhancedUserInterface" as CFString,
            enabled ? kCFBooleanTrue : kCFBooleanFalse
        )
    }

    public func setPosition(_ point: Point, on element: AXUIElement, windowID: WindowID) {
        var cgPoint = CGPoint(x: point.x, y: point.y)
        guard let axValue = AXValueCreate(.cgPoint, &cgPoint) else { return }
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, axValue)
    }

    public func setSize(_ size: Size, on element: AXUIElement, windowID: WindowID) {
        var cgSize = CGSize(width: size.width, height: size.height)
        guard let axValue = AXValueCreate(.cgSize, &cgSize) else { return }
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, axValue)
    }

    public func readSize(on element: AXUIElement, windowID: WindowID) -> Size? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value) == .success,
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

    public func raiseWindow(on element: AXUIElement, windowID: WindowID) {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }
}

/// Pushes AX frame updates in parallel across per-PID `.userInteractive` serial queues with
/// latest-frame coalescing, true last-applied-frame tracking, shrinking-before-growing ordering,
/// per-slot cross-PID tuck barriers, observed min-size readback, and safe parallel restore.
public final class LiveFramePusher: @unchecked Sendable {
    private final class PIDWorker: @unchecked Sendable {
        let pid: Int32
        let queue: DispatchQueue
        var pendingTucks: [WindowID: LiveTuckUpdate] = [:]
        var pending: [WindowID: LiveFrameUpdate] = [:]
        var lastAppliedFrames: [WindowID: Rect] = [:]
        var scheduledGeneration: UInt64 = 0
        var didCheckEnhancedUI = false
        var suppressedAppElement: AXUIElement?

        init(pid: Int32) {
            self.pid = pid
            self.queue = DispatchQueue(label: "dev.lattice.live-resize.\(pid)", qos: .userInteractive)
        }
    }

    private struct PendingTuckToken: Hashable {
        let windowID: WindowID
        let pid: Int32
    }

    private let backend: any LiveFrameBackend
    private let tuckBarrierTimeout: TimeInterval
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var pidWorkers: [Int32: PIDWorker] = [:]
    private var actualTuckedFramesByWindow: [WindowID: Rect] = [:]
    private var observedTuckedMinSizesByWindow: [WindowID: Size] = [:]

    // Dedicated condition protecting per-slot cross-PID tuck barrier state (never acquired while holding `lock`).
    private let tuckCondition = NSCondition()
    private var tuckConditionGen: UInt64 = 0
    private var inFlightTucksBySlot: [Int: Set<PendingTuckToken>] = [:]

    public init(
        backend: any LiveFrameBackend = AXLiveFrameBackend(),
        tuckBarrierTimeout: TimeInterval = 0.09
    ) {
        self.backend = backend
        self.tuckBarrierTimeout = max(0.01, tuckBarrierTimeout)
    }

    public func beginSession() {
        lock.lock()
        generation &+= 1
        let newGen = generation
        actualTuckedFramesByWindow.removeAll()
        observedTuckedMinSizesByWindow.removeAll()
        for worker in pidWorkers.values {
            worker.pendingTucks.removeAll()
            worker.pending.removeAll()
            worker.lastAppliedFrames.removeAll()
        }
        lock.unlock()

        tuckCondition.lock()
        tuckConditionGen = newGen
        inFlightTucksBySlot.removeAll()
        tuckCondition.broadcast()
        tuckCondition.unlock()
    }

    /// Returns native minimum sizes discovered via `readSize` when tucked background windows refused to shrink further.
    public func observedTuckedMinSizes() -> [WindowID: Size] {
        lock.lock()
        defer { lock.unlock() }
        return observedTuckedMinSizesByWindow
    }

    /// Returns the actual applied frame of each tucked background window after `applyTuck` completed.
    public func actualTuckedFrames() -> [WindowID: Rect] {
        lock.lock()
        defer { lock.unlock() }
        return actualTuckedFramesByWindow
    }

    /// Dispatches one-time background window pre-tucks (prioritized ahead of live frame pushes per PID,
    /// and synchronized via per-slot barriers so cross-PID active windows never shrink ahead of their tucked siblings).
    public func pushTucks(_ tucks: [LiveTuckUpdate]) {
        guard !tucks.isEmpty else { return }

        var workersToSchedule: [(worker: PIDWorker, gen: UInt64)] = []

        lock.lock()
        let currentGen = generation
        for tuck in tucks {
            let worker = workerLocked(for: tuck.pid)
            worker.pendingTucks[tuck.windowID] = tuck
            if worker.scheduledGeneration != currentGen {
                worker.scheduledGeneration = currentGen
                workersToSchedule.append((worker, currentGen))
            }
        }
        lock.unlock()

        tuckCondition.lock()
        if tuckConditionGen == currentGen {
            for tuck in tucks {
                if let slotKey = tuck.slotKey {
                    inFlightTucksBySlot[slotKey, default: []].insert(
                        PendingTuckToken(windowID: tuck.windowID, pid: tuck.pid)
                    )
                }
            }
        }
        tuckCondition.unlock()

        for (worker, gen) in workersToSchedule {
            worker.queue.async { [weak self] in
                self?.drainWorker(worker, sessionGen: gen)
            }
        }
    }

    /// Dispatches live frame updates with latest-frame-wins coalescing per window across per-PID queues.
    public func push(updates: [LiveFrameUpdate]) {
        guard !updates.isEmpty else { return }

        var newlyScheduled: [Int32: (worker: PIDWorker, gen: UInt64, hasShrinking: Bool)] = [:]
        var newlyScheduledOrder: [Int32] = []

        lock.lock()
        let currentGen = generation
        for update in updates {
            let worker = workerLocked(for: update.pid)
            if worker.lastAppliedFrames[update.windowID] == nil, let seed = update.initialFrame {
                worker.lastAppliedFrames[update.windowID] = seed
            }
            worker.pending[update.windowID] = update

            let baseline = worker.lastAppliedFrames[update.windowID] ?? update.initialFrame
            let isShrinking = baseline.map {
                update.targetFrame.width < $0.width - 0.5 || update.targetFrame.height < $0.height - 0.5
            } ?? false

            if worker.scheduledGeneration != currentGen {
                worker.scheduledGeneration = currentGen
                newlyScheduled[update.pid] = (worker, currentGen, isShrinking)
                newlyScheduledOrder.append(update.pid)
            } else if isShrinking, var existing = newlyScheduled[update.pid] {
                existing.hasShrinking = true
                newlyScheduled[update.pid] = existing
            }
        }
        lock.unlock()

        // Dispatch shrinking-window PIDs first so retreating windows open the gap ahead of advancing neighbors.
        for pid in newlyScheduledOrder {
            if let entry = newlyScheduled[pid], entry.hasShrinking {
                entry.worker.queue.async { [weak self] in
                    self?.drainWorker(entry.worker, sessionGen: entry.gen)
                }
            }
        }
        for pid in newlyScheduledOrder {
            if let entry = newlyScheduled[pid], !entry.hasShrinking {
                entry.worker.queue.async { [weak self] in
                    self?.drainWorker(entry.worker, sessionGen: entry.gen)
                }
            }
        }
    }

    public func endSessionAndWait(timeout: TimeInterval = 0.08) {
        finishSession(finalUpdates: [], raiseAfterRestore: [], timeout: timeout)
    }

    /// Ends the current drag session, applies final exact frames (e.g. restoring tucked background windows)
    /// concurrently across per-PID queues, restores `AXEnhancedUserInterface`, and optionally re-raises
    /// active foreground windows above restored background siblings.
    @discardableResult
    public func finishSession(
        finalUpdates: [LiveFrameUpdate],
        raiseAfterRestore: [LiveRaiseTarget] = [],
        timeout: TimeInterval = 0.30
    ) -> Bool {
        var finalByPID: [Int32: [LiveFrameUpdate]] = [:]
        for update in finalUpdates {
            finalByPID[update.pid, default: []].append(update)
        }

        var lastAppliedSnapshotByPID: [Int32: [WindowID: Rect]] = [:]

        lock.lock()
        generation &+= 1
        let finishGen = generation
        actualTuckedFramesByWindow.removeAll()
        observedTuckedMinSizesByWindow.removeAll()
        for pid in finalByPID.keys {
            _ = workerLocked(for: pid)
        }
        let activeWorkers = pidWorkers.values.filter { worker in
            let hadWork = worker.scheduledGeneration != 0
                || worker.didCheckEnhancedUI
                || worker.suppressedAppElement != nil
                || !(finalByPID[worker.pid]?.isEmpty ?? true)
            lastAppliedSnapshotByPID[worker.pid] = worker.lastAppliedFrames
            worker.pendingTucks.removeAll()
            worker.pending.removeAll()
            worker.lastAppliedFrames.removeAll()
            return hadWork
        }
        lock.unlock()

        // Immediately unblock any worker waiting on a cross-PID tuck barrier.
        tuckCondition.lock()
        tuckConditionGen = finishGen
        inFlightTucksBySlot.removeAll()
        tuckCondition.broadcast()
        tuckCondition.unlock()

        if activeWorkers.isEmpty && raiseAfterRestore.isEmpty {
            return true
        }

        let group = DispatchGroup()
        for worker in activeWorkers {
            let pidLastApplied = lastAppliedSnapshotByPID[worker.pid] ?? [:]
            let pidFinals = (finalByPID[worker.pid] ?? []).sorted { lhs, rhs in
                if lhs.isPriorityForeground != rhs.isPriorityForeground {
                    return lhs.isPriorityForeground && !rhs.isPriorityForeground
                }
                return lhs.windowID < rhs.windowID
            }

            group.enter()
            worker.queue.async { [weak self] in
                defer { group.leave() }
                guard let self else { return }

                // Ensure AXEnhancedUserInterface is suppressed while applying final restores for newly touched PIDs.
                var localSuppressed: AXUIElement?
                let candidateApp = pidFinals.first(where: { $0.appElement != nil })?.appElement

                self.lock.lock()
                let alreadyChecked = worker.didCheckEnhancedUI
                if !alreadyChecked && candidateApp != nil {
                    worker.didCheckEnhancedUI = true
                }
                self.lock.unlock()

                if !alreadyChecked,
                   let appEl = candidateApp,
                   self.backend.readEnhancedUI(on: appEl)
                {
                    self.backend.setEnhancedUI(false, on: appEl)
                    localSuppressed = appEl
                }

                for item in pidFinals {
                    self.lock.lock()
                    let stillCurrent = (self.generation == finishGen)
                    self.lock.unlock()
                    if !stillCurrent { break }

                    let prevFrame = pidLastApplied[item.windowID] ?? item.initialFrame
                    self.applyExactFinalFrame(item, lastApplied: prevFrame)
                }

                self.lock.lock()
                let storedAppEl = worker.suppressedAppElement
                worker.suppressedAppElement = nil
                worker.didCheckEnhancedUI = false
                if worker.scheduledGeneration < finishGen {
                    worker.scheduledGeneration = 0
                }
                self.lock.unlock()

                if let appEl = storedAppEl ?? localSuppressed {
                    self.backend.setEnhancedUI(true, on: appEl)
                }
            }
        }

        let completedRestores = group.wait(timeout: .now() + timeout) == .success

        if !raiseAfterRestore.isEmpty {
            let raiseGroup = DispatchGroup()
            var raisesByPID: [Int32: [LiveRaiseTarget]] = [:]
            for target in raiseAfterRestore {
                raisesByPID[target.pid, default: []].append(target)
            }
            lock.lock()
            let raiseWorkers = raisesByPID.map { (workerLocked(for: $0.key), $0.value) }
            lock.unlock()

            for (worker, targets) in raiseWorkers {
                raiseGroup.enter()
                worker.queue.async { [weak self] in
                    defer { raiseGroup.leave() }
                    guard let self else { return }
                    for target in targets {
                        self.lock.lock()
                        let stillCurrent = (self.generation == finishGen)
                        self.lock.unlock()
                        if !stillCurrent { break }
                        self.backend.raiseWindow(on: target.element, windowID: target.windowID)
                    }
                }
            }
            _ = raiseGroup.wait(timeout: .now() + 0.06)
        }

        return completedRestores
    }

    private func workerLocked(for pid: Int32) -> PIDWorker {
        if let existing = pidWorkers[pid] {
            return existing
        }
        let worker = PIDWorker(pid: pid)
        pidWorkers[pid] = worker
        return worker
    }

    private func drainWorker(_ worker: PIDWorker, sessionGen: UInt64) {
        defer {
            lock.lock()
            if worker.scheduledGeneration == sessionGen {
                worker.scheduledGeneration = 0
            }
            lock.unlock()
        }

        while true {
            lock.lock()
            guard generation == sessionGen else {
                lock.unlock()
                return
            }

            if worker.pendingTucks.isEmpty && worker.pending.isEmpty {
                worker.scheduledGeneration = 0
                lock.unlock()
                return
            }

            let tucks = worker.pendingTucks.values.sorted { $0.windowID < $1.windowID }
            worker.pendingTucks.removeAll(keepingCapacity: true)

            let snapshotApplied = worker.lastAppliedFrames
            let batch = worker.pending.values.sorted { lhs, rhs in
                if lhs.isPriorityForeground != rhs.isPriorityForeground {
                    return lhs.isPriorityForeground && !rhs.isPriorityForeground
                }
                let lhsBase = snapshotApplied[lhs.windowID] ?? lhs.initialFrame
                let rhsBase = snapshotApplied[rhs.windowID] ?? rhs.initialFrame
                let lhsShrinking = lhsBase.map {
                    lhs.targetFrame.width < $0.width - 0.5 || lhs.targetFrame.height < $0.height - 0.5
                } ?? false
                let rhsShrinking = rhsBase.map {
                    rhs.targetFrame.width < $0.width - 0.5 || rhs.targetFrame.height < $0.height - 0.5
                } ?? false
                if lhsShrinking != rhsShrinking {
                    return lhsShrinking && !rhsShrinking
                }
                return lhs.windowID < rhs.windowID
            }
            worker.pending.removeAll(keepingCapacity: true)

            let candidateApp = tucks.first(where: { $0.appElement != nil })?.appElement
                ?? batch.first(where: { $0.appElement != nil })?.appElement
            let needEnhancedCheck = !worker.didCheckEnhancedUI && candidateApp != nil
            if needEnhancedCheck {
                worker.didCheckEnhancedUI = true
            }
            lock.unlock()

            if needEnhancedCheck, let appEl = candidateApp, backend.readEnhancedUI(on: appEl) {
                backend.setEnhancedUI(false, on: appEl)
                lock.lock()
                if generation == sessionGen {
                    worker.suppressedAppElement = appEl
                } else {
                    lock.unlock()
                    backend.setEnhancedUI(true, on: appEl)
                    return
                }
                lock.unlock()
            }

            for tuck in tucks {
                lock.lock()
                let stillValid = (generation == sessionGen)
                lock.unlock()
                if !stillValid {
                    completeTuckToken(tuck, sessionGen: sessionGen)
                    return
                }

                let appliedRect = applyTuck(tuck)
                lock.lock()
                if generation == sessionGen {
                    worker.lastAppliedFrames[tuck.windowID] = appliedRect
                    actualTuckedFramesByWindow[tuck.windowID] = appliedRect
                    let minW = appliedRect.width > tuck.targetSize.width + 2.0 ? appliedRect.width : 0
                    let minH = appliedRect.height > tuck.targetSize.height + 2.0 ? appliedRect.height : 0
                    if minW > 0 || minH > 0 {
                        observedTuckedMinSizesByWindow[tuck.windowID] = Size(width: minW, height: minH)
                    }
                }
                lock.unlock()
                completeTuckToken(tuck, sessionGen: sessionGen)
            }

            for item in batch {
                lock.lock()
                let stillValid = (generation == sessionGen)
                let lastApplied = worker.lastAppliedFrames[item.windowID] ?? item.initialFrame
                lock.unlock()
                if !stillValid { return }

                let isShrinking = lastApplied.map {
                    item.targetFrame.width < $0.width - 0.5 || item.targetFrame.height < $0.height - 0.5
                } ?? false

                // If another PID is still tucking a hidden background window in this exact slot,
                // wait briefly before shrinking the active foreground window so the sibling never pokes out.
                if isShrinking, let slotKey = item.slotKey {
                    waitForCrossPIDTucks(inSlot: slotKey, excludingPID: worker.pid, sessionGen: sessionGen)
                    lock.lock()
                    let stillValidAfterWait = (generation == sessionGen)
                    // If a newer coalesced frame arrived while waiting, prefer the latest frame on next loop!
                    let superseded = worker.pending[item.windowID] != nil
                    lock.unlock()
                    if !stillValidAfterWait { return }
                    if superseded { continue }
                }

                if applyFastFrame(item.targetFrame, element: item.element, windowID: item.windowID, lastApplied: lastApplied) {
                    lock.lock()
                    if generation == sessionGen {
                        worker.lastAppliedFrames[item.windowID] = item.targetFrame
                    }
                    lock.unlock()
                }
            }
        }
    }

    private func completeTuckToken(_ tuck: LiveTuckUpdate, sessionGen: UInt64) {
        guard let slotKey = tuck.slotKey else { return }
        let token = PendingTuckToken(windowID: tuck.windowID, pid: tuck.pid)
        tuckCondition.lock()
        if tuckConditionGen == sessionGen {
            inFlightTucksBySlot[slotKey]?.remove(token)
            if inFlightTucksBySlot[slotKey]?.isEmpty == true {
                inFlightTucksBySlot.removeValue(forKey: slotKey)
            }
            tuckCondition.broadcast()
        }
        tuckCondition.unlock()
    }

    private func waitForCrossPIDTucks(inSlot slotKey: Int, excludingPID pid: Int32, sessionGen: UInt64) {
        let deadline = Date().addingTimeInterval(tuckBarrierTimeout)
        tuckCondition.lock()
        while tuckConditionGen == sessionGen {
            let pending = inFlightTucksBySlot[slotKey]
            let hasOtherPID = pending?.contains(where: { $0.pid != pid }) ?? false
            if !hasOtherPID {
                break
            }
            if !tuckCondition.wait(until: deadline) {
                break
            }
        }
        tuckCondition.unlock()
    }

    private func applyTuck(_ tuck: LiveTuckUpdate) -> Rect {
        backend.setSize(tuck.targetSize, on: tuck.element, windowID: tuck.windowID)
        let actualSize = backend.readSize(on: tuck.element, windowID: tuck.windowID) ?? tuck.targetSize

        let maxOriginX = max(tuck.slotBounds.minX, tuck.slotBounds.maxX - actualSize.width)
        let resolvedX: Double = {
            if tuck.anchorRight {
                return maxOriginX
            }
            return min(maxOriginX, max(tuck.slotBounds.minX, tuck.safeOrigin.x))
        }()

        let maxOriginY = max(tuck.slotBounds.minY, tuck.slotBounds.maxY - actualSize.height)
        let resolvedY: Double = {
            if tuck.anchorBottom {
                return maxOriginY
            }
            return min(maxOriginY, max(tuck.slotBounds.minY, tuck.safeOrigin.y))
        }()

        let origin = Point(x: resolvedX.rounded(), y: resolvedY.rounded())
        backend.setPosition(origin, on: tuck.element, windowID: tuck.windowID)
        return Rect(origin: origin, size: actualSize)
    }

    @discardableResult
    private func applyFastFrame(
        _ target: Rect,
        element: AXUIElement,
        windowID: WindowID,
        lastApplied: Rect?
    ) -> Bool {
        let posChanged = lastApplied.map {
            abs($0.x - target.x) > 0.5 || abs($0.y - target.y) > 0.5
        } ?? true
        let sizeChanged = lastApplied.map {
            abs($0.width - target.width) > 0.5 || abs($0.height - target.height) > 0.5
        } ?? true

        guard posChanged || sizeChanged else { return false }

        let isShrinking = lastApplied.map {
            target.width < $0.width - 0.5 || target.height < $0.height - 0.5
        } ?? false

        if isShrinking {
            if sizeChanged { backend.setSize(target.size, on: element, windowID: windowID) }
            if posChanged { backend.setPosition(target.origin, on: element, windowID: windowID) }
        } else {
            if posChanged { backend.setPosition(target.origin, on: element, windowID: windowID) }
            if sizeChanged { backend.setSize(target.size, on: element, windowID: windowID) }
        }
        return true
    }

    private func applyExactFinalFrame(_ item: LiveFrameUpdate, lastApplied: Rect?) {
        let target = item.targetFrame
        if item.isTuckRestore {
            // Restoring a tucked (smaller) background window: ALWAYS position to target.origin FIRST
            // so expanding to target.size happens strictly inside the slot behind the active window
            // (never spilling right/bottom onto adjacent monitors!).
            backend.setPosition(target.origin, on: item.element, windowID: item.windowID)
            backend.setSize(target.size, on: item.element, windowID: item.windowID)
            return
        }

        let isShrinking = lastApplied.map {
            target.width < $0.width - 0.5 || target.height < $0.height - 0.5
        } ?? true

        if isShrinking {
            backend.setSize(target.size, on: item.element, windowID: item.windowID)
            backend.setPosition(target.origin, on: item.element, windowID: item.windowID)
            backend.setSize(target.size, on: item.element, windowID: item.windowID)
        } else {
            backend.setPosition(target.origin, on: item.element, windowID: item.windowID)
            backend.setSize(target.size, on: item.element, windowID: item.windowID)
        }
    }
}
