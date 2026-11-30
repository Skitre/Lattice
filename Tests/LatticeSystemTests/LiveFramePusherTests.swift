import ApplicationServices
import Foundation
import LatticeCore
import LatticeSystem
import Testing

private final class MockLiveFrameBackend: LiveFrameBackend, @unchecked Sendable {
    enum Event: Equatable {
        case setEnhancedUI(Bool)
        case setSize(WindowID, Size)
        case setPosition(WindowID, Point)
        case readSize(WindowID)
        case raiseWindow(WindowID)
    }

    private let lock = NSLock()
    var enhancedUIEnabled = false
    var minSizesByWindow: [WindowID: Size] = [:]
    var delayOnFirstSetSizeWindow: WindowID?
    var firstSetSizeEntered: DispatchSemaphore?
    var firstSetSizeGate: DispatchSemaphore?
    private var didBlockOnce = false
    private(set) var events: [Event] = []
    private(set) var lastSizes: [WindowID: Size] = [:]
    private(set) var lastPositions: [WindowID: Point] = [:]

    func readEnhancedUI(on appElement: AXUIElement) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return enhancedUIEnabled
    }

    func setEnhancedUI(_ enabled: Bool, on appElement: AXUIElement) {
        lock.lock()
        enhancedUIEnabled = enabled
        events.append(.setEnhancedUI(enabled))
        lock.unlock()
    }

    func setSize(_ size: Size, on element: AXUIElement, windowID: WindowID) {
        var shouldGate = false
        var entered: DispatchSemaphore?
        var gate: DispatchSemaphore?

        lock.lock()
        let minS = minSizesByWindow[windowID] ?? .zero
        let clamped = Size(width: max(size.width, minS.width), height: max(size.height, minS.height))
        lastSizes[windowID] = clamped
        events.append(.setSize(windowID, size))
        if delayOnFirstSetSizeWindow == windowID && !didBlockOnce {
            didBlockOnce = true
            shouldGate = true
            entered = firstSetSizeEntered
            gate = firstSetSizeGate
        }
        lock.unlock()

        if shouldGate {
            entered?.signal()
            _ = gate?.wait(timeout: .now() + 2.0)
        }
    }

    func setPosition(_ point: Point, on element: AXUIElement, windowID: WindowID) {
        lock.lock()
        lastPositions[windowID] = point
        events.append(.setPosition(windowID, point))
        lock.unlock()
    }

    func readSize(on element: AXUIElement, windowID: WindowID) -> Size? {
        lock.lock()
        defer { lock.unlock() }
        events.append(.readSize(windowID))
        return lastSizes[windowID]
    }

    func raiseWindow(on element: AXUIElement, windowID: WindowID) {
        lock.lock()
        events.append(.raiseWindow(windowID))
        lock.unlock()
    }

    func snapshotEvents() -> [Event] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }

    func frame(for windowID: WindowID) -> Rect? {
        lock.lock()
        defer { lock.unlock() }
        guard let p = lastPositions[windowID], let s = lastSizes[windowID] else { return nil }
        return Rect(origin: p, size: s)
    }
}

@Suite("LiveFramePusher")
struct LiveFramePusherTests {
    private func dummyElement() -> AXUIElement {
        AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
    }

    @Test("Ending a session mid-batch never deadlocks subsequent drag sessions for the same PID")
    func midBatchSessionEndDoesNotDeadlockNextSession() {
        let backend = MockLiveFrameBackend()
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        backend.delayOnFirstSetSizeWindow = 1
        backend.firstSetSizeEntered = entered
        backend.firstSetSizeGate = gate

        let pusher = LiveFramePusher(backend: backend)
        let el = dummyElement()

        // Session 1: push 2 windows on same PID; block inside window 1's setSize, then end session mid-batch!
        pusher.beginSession()
        pusher.push(updates: [
            LiveFrameUpdate(
                windowID: 1,
                pid: 100,
                element: el,
                appElement: el,
                targetFrame: Rect(x: 0, y: 0, width: 400, height: 800),
                previousFrame: Rect(x: 0, y: 0, width: 500, height: 800),
                isPriorityForeground: true
            ),
            LiveFrameUpdate(
                windowID: 2,
                pid: 100,
                element: el,
                appElement: el,
                targetFrame: Rect(x: 410, y: 0, width: 600, height: 800),
                previousFrame: Rect(x: 510, y: 0, width: 500, height: 800),
                isPriorityForeground: true
            ),
        ])

        #expect(entered.wait(timeout: .now() + 1.0) == .success)

        // End session while worker is blocked mid-batch, then release gate.
        let endDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            pusher.endSessionAndWait(timeout: 0.5)
            endDone.signal()
        }
        Thread.sleep(forTimeInterval: 0.02)
        gate.signal()
        #expect(endDone.wait(timeout: .now() + 1.0) == .success)

        // Session 2 on the EXACT SAME PID must still execute cleanly (previously deadlocked forever!).
        pusher.beginSession()
        pusher.push(updates: [
            LiveFrameUpdate(
                windowID: 1,
                pid: 100,
                element: el,
                appElement: el,
                targetFrame: Rect(x: 0, y: 0, width: 350, height: 800),
                previousFrame: Rect(x: 0, y: 0, width: 400, height: 800),
                isPriorityForeground: true
            ),
        ])

        // Wait briefly for worker to drain and verify width 350 was applied.
        var applied350 = false
        for _ in 0..<50 {
            if backend.snapshotEvents().contains(.setSize(1, Size(width: 350, height: 800))) {
                applied350 = true
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        pusher.endSessionAndWait(timeout: 0.5)
        #expect(applied350)
    }

    @Test("Coalescing tracks true last-applied frame so skipped intermediate frames never drop position changes")
    func coalescingUsesLastAppliedFrame() {
        let backend = MockLiveFrameBackend()
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        backend.delayOnFirstSetSizeWindow = 99
        backend.firstSetSizeEntered = entered
        backend.firstSetSizeGate = gate

        let pusher = LiveFramePusher(backend: backend)
        let el = dummyElement()
        pusher.beginSession()

        // First push blocks the worker briefly on window 99 while window 2 receives two coalesced updates.
        pusher.push(updates: [
            LiveFrameUpdate(
                windowID: 99,
                pid: 200,
                element: el,
                appElement: nil,
                targetFrame: Rect(x: 0, y: 0, width: 300, height: 800),
                previousFrame: Rect(x: 0, y: 0, width: 400, height: 800),
                isPriorityForeground: true
            ),
        ])
        #expect(entered.wait(timeout: .now() + 1.0) == .success)

        // Update A moves X from 500 -> 600 and width 500 -> 400.
        pusher.push(updates: [
            LiveFrameUpdate(
                windowID: 2,
                pid: 200,
                element: el,
                appElement: nil,
                targetFrame: Rect(x: 600, y: 0, width: 400, height: 800),
                previousFrame: Rect(x: 500, y: 0, width: 500, height: 800),
                isPriorityForeground: true
            ),
        ])
        // Update B coalesces on top of Update A with the SAME X=600, changing only width 400 -> 390.
        // Even if caller passes dropped Update A (x=600) as previousFrame, LiveFramePusher MUST still
        // compare against the true seeded/last-applied frame (x=500) and emit setPosition(600)!
        pusher.push(updates: [
            LiveFrameUpdate(
                windowID: 2,
                pid: 200,
                element: el,
                appElement: nil,
                targetFrame: Rect(x: 600, y: 0, width: 390, height: 800),
                previousFrame: Rect(x: 600, y: 0, width: 400, height: 800),
                isPriorityForeground: true
            ),
        ])

        gate.signal()

        var gotPosition600 = false
        for _ in 0..<50 {
            let events = backend.snapshotEvents()
            if events.contains(.setPosition(2, Point(x: 600, y: 0)))
                && events.contains(.setSize(2, Size(width: 390, height: 800)))
            {
                gotPosition600 = true
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        pusher.endSessionAndWait(timeout: 0.5)
        #expect(gotPosition600)
    }

    @Test("Tucks run before live frames, clamp right-anchored origin using readback size, and finishSession restores all windows and AXEnhancedUI")
    func tucksOrderClampAndFinishRestore() {
        let backend = MockLiveFrameBackend()
        backend.enhancedUIEnabled = true
        // Simulate background window 21 having a native minimum width of 420px (larger than requested 200px tuck!).
        backend.minSizesByWindow[21] = Size(width: 420, height: 300)

        let pusher = LiveFramePusher(backend: backend)
        let el = dummyElement()

        pusher.beginSession()
        // Push a right-anchored tuck for background window 21 in Slot 1 [720..1420] + shrinking & growing foreground windows on same PID.
        pusher.pushTucks([
            LiveTuckUpdate(
                windowID: 21,
                pid: 300,
                element: el,
                appElement: el,
                safeOrigin: Point(x: 1220, y: 35),
                targetSize: Size(width: 200, height: 800),
                slotBounds: Rect(x: 720, y: 35, width: 700, height: 800),
                anchorRight: true,
                anchorBottom: false
            ),
        ])
        pusher.push(updates: [
            // Growing foreground window 10
            LiveFrameUpdate(
                windowID: 10,
                pid: 300,
                element: el,
                appElement: el,
                targetFrame: Rect(x: 10, y: 35, width: 800, height: 800),
                previousFrame: Rect(x: 10, y: 35, width: 700, height: 800),
                isPriorityForeground: true
            ),
            // Shrinking foreground window 20
            LiveFrameUpdate(
                windowID: 20,
                pid: 300,
                element: el,
                appElement: el,
                targetFrame: Rect(x: 820, y: 35, width: 600, height: 800),
                previousFrame: Rect(x: 720, y: 35, width: 700, height: 800),
                isPriorityForeground: true
            ),
        ])

        // Wait for worker to process tuck + live frames.
        var ready = false
        for _ in 0..<60 {
            let events = backend.snapshotEvents()
            if events.contains(.setSize(10, Size(width: 800, height: 800)))
                && events.contains(.setPosition(21, Point(x: 1000, y: 35)))
            {
                ready = true
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(ready)

        let midEvents = backend.snapshotEvents()
        // 1) AXEnhancedUserInterface was disabled once at session start.
        #expect(midEvents.first == .setEnhancedUI(false))
        // 2) Window 21 clamped to actualWidth 420 -> anchored to slotBounds.maxX (1420) - 420 = 1000 (ZERO spill past 1420!).
        #expect(backend.frame(for: 21) == Rect(x: 1000, y: 35, width: 420, height: 800))
        // 3) Tuck of window 21 ran BEFORE foreground window 20 and 10.
        let tuckPosIdx = midEvents.firstIndex(of: .setPosition(21, Point(x: 1000, y: 35)))
        let shrinkIdx = midEvents.firstIndex(of: .setSize(20, Size(width: 600, height: 800)))
        let growIdx = midEvents.firstIndex(of: .setSize(10, Size(width: 800, height: 800)))
        #expect(tuckPosIdx != nil && shrinkIdx != nil && growIdx != nil)
        if let t = tuckPosIdx, let s = shrinkIdx, let g = growIdx {
            #expect(t < s)
            #expect(s < g) // Shrinking window 20 applied BEFORE growing window 10!
        }

        // 4) finishSession restores background window 21 to final Slot 1 frame and re-enables AXEnhancedUserInterface.
        pusher.finishSession(
            finalUpdates: [
                LiveFrameUpdate(
                    windowID: 21,
                    pid: 300,
                    element: el,
                    appElement: el,
                    targetFrame: Rect(x: 820, y: 35, width: 600, height: 800),
                    previousFrame: nil,
                    isPriorityForeground: false
                ),
            ],
            timeout: 0.5
        )
        #expect(backend.frame(for: 21) == Rect(x: 820, y: 35, width: 600, height: 800))
        #expect(backend.enhancedUIEnabled == true)
    }

    @Test("Cross-PID per-slot tuck barrier holds shrinking foreground window until slow background sibling finishes tucking and reports observed min-size")
    func crossPIDTuckBarrierAndObservedMinSize() {
        let backend = MockLiveFrameBackend()
        let tuckEntered = DispatchSemaphore(value: 0)
        let tuckGate = DispatchSemaphore(value: 0)
        backend.delayOnFirstSetSizeWindow = 11
        backend.firstSetSizeEntered = tuckEntered
        backend.firstSetSizeGate = tuckGate
        // Background window 11 refuses to shrink below 480px.
        backend.minSizesByWindow[11] = Size(width: 480, height: 300)

        let pusher = LiveFramePusher(backend: backend, tuckBarrierTimeout: 0.5)
        let el = dummyElement()
        pusher.beginSession()

        // Slot 0: Background window 11 on slow PID 500, Active window 10 on fast PID 400.
        pusher.pushTucks([
            LiveTuckUpdate(
                windowID: 11,
                pid: 500,
                element: el,
                appElement: nil,
                safeOrigin: Point(x: 10, y: 35),
                targetSize: Size(width: 220, height: 800),
                slotBounds: Rect(x: 10, y: 35, width: 700, height: 800),
                anchorRight: false,
                anchorBottom: false,
                slotKey: 0
            ),
        ])
        #expect(tuckEntered.wait(timeout: .now() + 1.0) == .success)

        // Immediately push a shrink for foreground window 10 on PID 400 (same slotKey: 0).
        pusher.push(updates: [
            LiveFrameUpdate(
                windowID: 10,
                pid: 400,
                element: el,
                appElement: nil,
                targetFrame: Rect(x: 10, y: 35, width: 520, height: 800),
                previousFrame: Rect(x: 10, y: 35, width: 700, height: 800),
                isPriorityForeground: true,
                slotKey: 0
            ),
        ])

        // While window 11's tuck is gated, foreground window 10 MUST NOT have shrunk yet!
        Thread.sleep(forTimeInterval: 0.03)
        #expect(!backend.snapshotEvents().contains(.setSize(10, Size(width: 520, height: 800))))

        // Release window 11's tuck; window 11 finishes positioning, then window 10 shrinks!
        tuckGate.signal()

        var bothDone = false
        for _ in 0..<60 {
            let events = backend.snapshotEvents()
            if events.contains(.setSize(10, Size(width: 520, height: 800)))
                && events.contains(.setPosition(11, Point(x: 10, y: 35)))
            {
                bothDone = true
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(bothDone)

        let events = backend.snapshotEvents()
        let tuckPosIdx = try! #require(events.firstIndex(of: .setPosition(11, Point(x: 10, y: 35))))
        let activeShrinkIdx = try! #require(events.firstIndex(of: .setSize(10, Size(width: 520, height: 800))))
        #expect(tuckPosIdx < activeShrinkIdx)

        // Observed native min-size of window 11 (480px > requested 220px) is immediately reported!
        let observedMins = pusher.observedTuckedMinSizes()
        #expect(observedMins[11]?.width == 480.0)

        pusher.endSessionAndWait(timeout: 0.5)
    }

    @Test("finishSession restores tucked background windows via position-before-size (no right-edge spill) and raises active windows afterwards")
    func finishSessionTuckRestorePositionsFirstThenRaisesActive() {
        let backend = MockLiveFrameBackend()
        let pusher = LiveFramePusher(backend: backend)
        let el = dummyElement()

        pusher.beginSession()
        pusher.finishSession(
            finalUpdates: [
                LiveFrameUpdate(
                    windowID: 21,
                    pid: 600,
                    element: el,
                    appElement: nil,
                    targetFrame: Rect(x: 820, y: 35, width: 600, height: 800),
                    previousFrame: Rect(x: 1220, y: 35, width: 200, height: 800),
                    isPriorityForeground: false,
                    slotKey: 1,
                    isTuckRestore: true
                ),
            ],
            raiseAfterRestore: [
                LiveRaiseTarget(windowID: 20, pid: 601, element: el),
            ],
            timeout: 0.5
        )

        let events = backend.snapshotEvents()
        let posIdx = try! #require(events.firstIndex(of: .setPosition(21, Point(x: 820, y: 35))))
        let sizeIdx = try! #require(events.firstIndex(of: .setSize(21, Size(width: 600, height: 800))))
        let raiseIdx = try! #require(events.firstIndex(of: .raiseWindow(20)))
        // Position MUST precede size so expanding never shoots 400px past slot right edge onto an adjacent monitor!
        #expect(posIdx < sizeIdx)
        // Active foreground window MUST be raised AFTER background sibling restores!
        #expect(sizeIdx < raiseIdx)
        // Only 1 setSize (not 2 redundant setSize calls) for tuck restore!
        #expect(events.filter { $0 == .setSize(21, Size(width: 600, height: 800)) }.count == 1)
    }
}
