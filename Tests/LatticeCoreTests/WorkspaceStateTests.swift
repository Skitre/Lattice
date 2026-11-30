import Foundation
import LatticeCore
import Testing

@Suite("WorkspaceState & MinimumSizeCache")
struct WorkspaceStateTests {
    @Test("Maintains independent layout modes per display")
    func perDisplayLayouts() {
        var state = WorkspaceState(defaultLayoutMode: .grid)
        state.setLayout(.side, for: 1)
        state.setLayout(.columns, for: 2)

        #expect(state.workspace(for: 1).layoutMode == .side)
        #expect(state.workspace(for: 2).layoutMode == .columns)
        #expect(state.workspace(for: 3).layoutMode == .grid)
    }

    @Test("TileSlot supports push, activate, cycle, and removal")
    func tileSlotOperations() {
        var slot = TileSlot(windowIDs: [10], activeWindowID: 10)
        slot.push(20, makeActive: true)
        slot.push(30, makeActive: false)
        #expect(slot.windowIDs == [10, 20, 30])
        #expect(slot.activeWindowID == 20)

        let next = slot.cycle(delta: 1)
        #expect(next == 30)
        let prev = slot.cycle(delta: -1)
        #expect(prev == 20)

        #expect(slot.remove(20) == true)
        #expect(slot.windowIDs == [10, 30])
        #expect(slot.activeWindowID == 30)
    }

    @Test("Reconcile respects lastTile and mainTile placements plus full-screen stacking")
    func reconcilePlacementAndStacking() {
        var lastState = WorkspaceState(defaultMaxTiles: 3)
        let lastConfig = TilingConfig(defaultMaxTiles: 3, fullScreenBehavior: .stack, newWindowPlacement: .lastTile)

        let first = lastState.reconcile(tileableWindowIDs: [10, 20, 30], for: 1, config: lastConfig)
        #expect(first == [10, 20, 30])

        let second = lastState.reconcile(tileableWindowIDs: [30, 40, 10], for: 1, config: lastConfig)
        #expect(second == [10, 30, 40])

        // 4th window stacks into last slot when full
        _ = lastState.reconcile(tileableWindowIDs: [10, 30, 40, 50], for: 1, config: lastConfig)
        let wsLast = lastState.workspace(for: 1)
        #expect(wsLast.tiles.count == 3)
        #expect(wsLast.tiles[2].windowIDs == [40, 50])
        #expect(wsLast.tiles[2].activeWindowID == 50)

        // Closing 30 promotes waiting window 40 from stack to freed slot
        _ = lastState.reconcile(tileableWindowIDs: [10, 40, 50], for: 1, config: lastConfig)
        #expect(lastState.workspace(for: 1).tiles.count == 3)

        // mainTile placement puts newly opened window at slot 0 and folds bumped trailing window into stack
        var mainState = WorkspaceState(defaultMaxTiles: 2)
        let mainConfig = TilingConfig(defaultMaxTiles: 2, fullScreenBehavior: .stack, newWindowPlacement: .mainTile)
        _ = mainState.reconcile(tileableWindowIDs: [1, 2], for: 1, config: mainConfig)
        #expect(mainState.workspace(for: 1).orderedWindowIDs == [2, 1])

        _ = mainState.reconcile(tileableWindowIDs: [1, 2, 3], for: 1, config: mainConfig)
        let wsMain = mainState.workspace(for: 1)
        #expect(wsMain.tiles.count == 2)
        #expect(wsMain.tiles[0].activeWindowID == 3)
        #expect(wsMain.tiles[1].windowIDs.contains(1))
    }

    @Test("Reconcile supports floatCenter overflow and lowering maxTiles")
    func floatCenterAndMaxTileLimit() {
        var state = WorkspaceState(defaultMaxTiles: 3)
        let config = TilingConfig(defaultMaxTiles: 3, fullScreenBehavior: .floatCenter, newWindowPlacement: .lastTile)

        _ = state.reconcile(tileableWindowIDs: [1, 2, 3, 4], for: 1, config: config)
        #expect(state.workspace(for: 1).tiles.count == 3)
        #expect(state.workspace(for: 1).floatingOverflowIDs == [4])

        state.setMaxTiles(2, for: 1)
        _ = state.reconcile(tileableWindowIDs: [1, 2, 3, 4], for: 1, config: config)
        #expect(state.workspace(for: 1).tiles.count == 2)
        #expect(state.workspace(for: 1).floatingOverflowIDs.contains(3))
        #expect(state.workspace(for: 1).floatingOverflowIDs.contains(4))
    }

    @Test("Supports swapping, stacking, promoting to main, zoom, and cross-display move")
    func windowMutations() {
        var state = WorkspaceState(defaultMaxTiles: 3)
        let config = TilingConfig(defaultMaxTiles: 3, fullScreenBehavior: .stack, newWindowPlacement: .lastTile)
        state.reconcile(tileableWindowIDs: [1, 2, 3], for: 1, config: config)

        state.swapWindows(1, 3, on: 1)
        #expect(state.workspace(for: 1).orderedWindowIDs == [3, 2, 1])

        state.promoteToMain(2, on: 1)
        #expect(state.workspace(for: 1).orderedWindowIDs == [2, 3, 1])

        state.stackWindow(1, ontoTile: 0, on: 1)
        #expect(state.workspace(for: 1).tiles.count == 2)
        #expect(state.workspace(for: 1).tiles[0].windowIDs == [2, 1])
        #expect(state.workspace(for: 1).tiles[0].activeWindowID == 1)

        #expect(state.toggleZoom(1, on: 1) == true)
        #expect(state.workspace(for: 1).zoomedWindowID == 1)
        #expect(state.toggleZoom(1, on: 1) == false)

        state.moveWindow(1, from: 1, to: 2, targetSlot: nil, stack: false, config: config)
        #expect(state.slotIndex(containing: 1, on: 1) == nil)
        #expect(state.slotIndex(containing: 1, on: 2) == 0)
    }

    @Test("MinimumSizeCache respects confirmThreshold and records bounce-back dimensions")
    func minimumSizeCacheRecordsBounceBack() {
        var cache = MinimumSizeCache()
        let req = Rect(x: 0, y: 0, width: 320, height: 400)
        let actual = Rect(x: 0, y: 0, width: 480, height: 401)

        // First observation with confirmThreshold = 2 stays in suspect state
        let first = cache.recordObservedBounceBack(
            bundleID: "com.example.chat",
            requested: req,
            actual: actual,
            tolerance: 4.0,
            confirmThreshold: 2
        )
        #expect(first == false)
        #expect(cache.minSize(for: "com.example.chat") == nil)

        // Second observation confirms and persists
        let second = cache.recordObservedBounceBack(
            bundleID: "com.example.chat",
            requested: req,
            actual: actual,
            tolerance: 4.0,
            confirmThreshold: 2
        )
        #expect(second == true)
        #expect(cache.minSize(for: "com.example.chat") == Size(width: 480, height: 0))

        cache.reset()
        #expect(cache.minSize(for: "com.example.chat") == nil)
    }

    @Test("Multi-Space reconcile preserves off-Space slots, stacks, and zoom in awayTiles and restores them on return")
    func multiSpaceAwayPreservationAndRestore() {
        var state = WorkspaceState(defaultMaxTiles: 2)
        let config = TilingConfig(defaultMaxTiles: 2, fullScreenBehavior: .stack, newWindowPlacement: .lastTile)

        // Space 1 active with windows [1, 2, 3] -> slot 0: [1], slot 1: [2, 3] (3 active), zoomed 1
        _ = state.reconcile(
            tileableWindowIDs: [1, 2, 3],
            for: 1,
            config: config,
            allLiveWindowIDs: [1, 2, 3, 4]
        )
        _ = state.toggleZoom(1, on: 1)
        #expect(state.workspace(for: 1).tiles.count == 2)
        #expect(state.workspace(for: 1).tiles[1].windowIDs == [2, 3])
        #expect(state.workspace(for: 1).zoomedWindowID == 1)

        // Switch to Space 2 where only window [4] is visible, while [1, 2, 3] remain alive on Space 1
        _ = state.reconcile(
            tileableWindowIDs: [4],
            for: 1,
            config: config,
            allLiveWindowIDs: [1, 2, 3, 4]
        )
        let onSpace2 = state.workspace(for: 1)
        #expect(onSpace2.orderedWindowIDs == [4])
        #expect(onSpace2.zoomedWindowID == nil)
        #expect(onSpace2.awayTiles.count == 2)
        #expect(onSpace2.awayZoomedWindowIDs == [1])

        // Switch back to Space 1 (window 2 was genuinely closed in the meantime, 1 & 3 & 4 remain alive)
        _ = state.reconcile(
            tileableWindowIDs: [1, 3],
            for: 1,
            config: config,
            allLiveWindowIDs: [1, 3, 4]
        )
        let backOnSpace1 = state.workspace(for: 1)
        #expect(backOnSpace1.tiles.count == 2)
        #expect(backOnSpace1.tiles[0].windowIDs == [1])
        #expect(backOnSpace1.tiles[1].windowIDs == [3])
        #expect(backOnSpace1.zoomedWindowID == 1)
        #expect(backOnSpace1.awayTiles.flatMap(\.windowIDs) == [4])
    }

    @Test("Swapping swaps only single active windows, leaving stacked siblings in their original tile")
    func singleWindowSwapDecoupledFromSlot() {
        var state = WorkspaceState(defaultMaxTiles: 2)
        let config = TilingConfig(defaultMaxTiles: 2, fullScreenBehavior: .stack, newWindowPlacement: .lastTile)

        // Slot 0: [1, 2] (2 active), Slot 1: [3]
        _ = state.reconcile(tileableWindowIDs: [1, 3], for: 1, config: config)
        _ = state.reconcile(tileableWindowIDs: [1, 3, 2], for: 1, config: config)
        // Ensure window 1 is in slot 0 and active, window 2 is stacked in slot 0
        state.stackWindow(2, ontoTile: 0, on: 1)
        state.activateWindow(1, on: 1)
        #expect(state.workspace(for: 1).tiles[0].windowIDs == [1, 2])
        #expect(state.workspace(for: 1).tiles[1].windowIDs == [3])

        // Swap ONLY window 1 with slot 1 (window 3)
        state.swapWindow(1, withTile: 1, on: 1)
        let ws = state.workspace(for: 1)
        #expect(ws.tiles[0].windowIDs == [3, 2])
        #expect(ws.tiles[0].activeWindowID == 3)
        #expect(ws.tiles[1].windowIDs == [1])
        #expect(ws.tiles[1].activeWindowID == 1)
    }

    @Test("Manual stack stays intact across reconcile and supports unstackWindow")
    func manualStackPersistsAndUnstacks() {
        var state = WorkspaceState(defaultMaxTiles: 2)
        let config = TilingConfig(defaultMaxTiles: 2, fullScreenBehavior: .stack, newWindowPlacement: .lastTile)

        _ = state.reconcile(tileableWindowIDs: [1, 2], for: 1, config: config)
        state.stackWindow(1, ontoTile: 1, on: 1)
        #expect(state.workspace(for: 1).tiles.count == 1)
        #expect(state.workspace(for: 1).tiles[0].windowIDs == [2, 1])
        #expect(state.workspace(for: 1).tiles[0].isManuallyStacked == true)

        // Subsequent reconcile must NOT auto-split the manual stack back into 2 slots
        _ = state.reconcile(tileableWindowIDs: [1, 2], for: 1, config: config)
        #expect(state.workspace(for: 1).tiles.count == 1)
        #expect(state.workspace(for: 1).tiles[0].windowIDs == [2, 1])

        // Unstack splits window 1 out into its own slot and clears manual flag
        let unstacked = state.unstackWindow(1, on: 1)
        #expect(unstacked == true)
        #expect(state.workspace(for: 1).tiles.count == 2)
        #expect(state.workspace(for: 1).tiles[0].windowIDs == [2])
        #expect(state.workspace(for: 1).tiles[0].isManuallyStacked == false)
        #expect(state.workspace(for: 1).tiles[1].windowIDs == [1])
    }

    @Test("Cross-display single-window swap exchanges only dragged window and target active window")
    func crossDisplaySingleWindowSwap() {
        var state = WorkspaceState(defaultMaxTiles: 2)
        let config = TilingConfig(defaultMaxTiles: 2, fullScreenBehavior: .stack, newWindowPlacement: .lastTile)

        _ = state.reconcile(tileableWindowIDs: [1], for: 1, config: config)
        _ = state.reconcile(tileableWindowIDs: [10], for: 2, config: config)
        state.stackWindow(2, ontoTile: 0, on: 1)
        state.activateWindow(1, on: 1)

        let swappedTarget = state.swapWindowsAcrossDisplays(
            sourceWindowID: 1,
            sourceDisplay: 1,
            targetDisplay: 2,
            targetSlot: 0
        )

        #expect(swappedTarget == 10)
        #expect(state.workspace(for: 1).tiles[0].windowIDs == [10, 2])
        #expect(state.workspace(for: 1).tiles[0].activeWindowID == 10)
        #expect(state.workspace(for: 2).tiles[0].windowIDs == [1])
        #expect(state.workspace(for: 2).tiles[0].activeWindowID == 1)
    }

    @Test("MinimumSizeCache ignores oversized bounce-backs and sanitizes poisoned JSON")
    func minimumSizeCacheSanitizesOversizedDimensions() throws {
        var cache = MinimumSizeCache()
        let recordedOversized = cache.recordObservedBounceBack(
            bundleID: "com.openai.codex",
            requested: Rect(x: 0, y: 0, width: 600, height: 1390),
            actual: Rect(x: 0, y: 0, width: 900, height: 1400),
            confirmThreshold: 1
        )
        #expect(!recordedOversized)
        #expect(cache.minSize(for: "com.openai.codex") == nil)

        let recordedPartial = cache.recordObservedBounceBack(
            bundleID: "com.openai.codex",
            requested: Rect(x: 0, y: 0, width: 400, height: 1390),
            actual: Rect(x: 0, y: 0, width: 480, height: 1400),
            confirmThreshold: 1
        )
        #expect(recordedPartial)
        #expect(cache.minSize(for: "com.openai.codex") == Size(width: 480, height: 0))

        let poisonedJSON = """
        {"entries":{"com.openai.codex":{"width":480,"height":1400},"bad.app":{"width":1200,"height":1410}}}
        """
        let decoded = try JSONDecoder().decode(MinimumSizeCache.self, from: Data(poisonedJSON.utf8))
        #expect(decoded.minSize(for: "com.openai.codex") == Size(width: 480, height: 0))
        #expect(decoded.minSize(for: "bad.app") == nil)
    }

    @Test("HoverBar and Overview card reorganization moves non-active stacked windows and respects maxTiles on unstack")
    func overviewCardReorganizationAndUnstackLimit() {
        var state = WorkspaceState(defaultLayoutMode: .columns, defaultMaxTiles: 3)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, defaultMaxTiles: 3, newWindowPlacement: .lastTile)
        state.setMaxTiles(3, for: 1)
        state.setMaxTiles(2, for: 2)

        state.reconcile(tileableWindowIDs: [1, 2], for: 1, config: config)
        state.stackWindow(3, ontoTile: 0, on: 1) // Slot 0 has [1, 3] (3 active)
        state.activateWindow(1, on: 1)          // Now 1 is active, 3 is non-active stacked sibling
        state.reconcile(tileableWindowIDs: [10], for: 2, config: config)

        // Move non-active sibling 3 from slot 0 into slot 1 on display 1 -> slot 0 keeps [1], slot 1 has [2, 3]
        state.stackWindow(3, ontoTile: 1, on: 1)
        #expect(state.workspace(for: 1).tiles[0].windowIDs == [1])
        #expect(state.workspace(for: 1).tiles[1].windowIDs == [2, 3])
        #expect(state.workspace(for: 1).tiles[1].activeWindowID == 3)

        // Unstack 3 on display 1 succeeds since 2 < maxTiles(3)
        let unstacked = state.unstackWindow(3, on: 1)
        #expect(unstacked)
        #expect(state.workspace(for: 1).tiles.count == 3)

        // Move 3 across display into display 2's slot 0 -> stacks alongside 10
        state.moveWindow(3, from: 1, to: 2, targetSlot: 0, stack: true, config: config)
        #expect(state.workspace(for: 1).tiles.count == 2)
        #expect(state.workspace(for: 2).tiles[0].windowIDs == [10, 3])
        #expect(state.workspace(for: 2).tiles[0].activeWindowID == 3)

        // Lower maxTiles on display 2 to 1 -> cannot unstack
        state.setMaxTiles(1, for: 2)
        let unstackedBlocked = state.unstackWindow(3, on: 2)
        #expect(!unstackedBlocked)
    }

    @Test("unstackWindow supports explicit insertAt side and reconcile prunes windows moved to another display")
    func unstackInsertAtAndCrossDisplayReconcilePurge() {
        var state = WorkspaceState(defaultLayoutMode: .columns, defaultMaxTiles: 2)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, defaultMaxTiles: 2, newWindowPlacement: .lastTile)
        state.setMaxTiles(2, for: 1)

        // Collapse 2 windows into 1 tile on display 1, then unstack window 2 to the left (insertAt: 0)
        state.reconcile(tileableWindowIDs: [1, 2], for: 1, config: config)
        state.stackWindow(1, ontoTile: 1, on: 1)
        #expect(state.workspace(for: 1).tiles.count == 1)
        let splitLeft = state.unstackWindow(1, on: 1, insertAt: 0)
        #expect(splitLeft)
        #expect(state.workspace(for: 1).tiles.count == 2)
        #expect(state.workspace(for: 1).tiles[0].windowIDs == [1])
        #expect(state.workspace(for: 1).tiles[1].windowIDs == [2])

        // Re-stack onto slot 0, then split window 2 to the right (insertAt: 1)
        state.stackWindow(2, ontoTile: 0, on: 1)
        #expect(state.workspace(for: 1).tiles.count == 1)
        let splitRight = state.unstackWindow(2, on: 1, insertAt: 1)
        #expect(splitRight)
        #expect(state.workspace(for: 1).tiles[0].windowIDs == [1])
        #expect(state.workspace(for: 1).tiles[1].windowIDs == [2])

        // Window 2 moved onto display 2 (so onScreenWindowIDs contains 1, 2, 3 while display 1 only sees 1; window 99 is off-Space)
        state.reconcile(
            tileableWindowIDs: [1, 99],
            for: 1,
            config: config,
            allLiveWindowIDs: [1, 2, 99],
            onScreenWindowIDs: [1, 2]
        )
        // Next pass: 99 goes off-Space, 2 stays on display 2 -> 99 parked in awayTiles, 2 NOT parked in display 1 awayTiles
        state.reconcile(
            tileableWindowIDs: [1],
            for: 1,
            config: config,
            allLiveWindowIDs: [1, 2, 99],
            onScreenWindowIDs: [1, 2]
        )
        #expect(state.workspace(for: 1).awayTiles.flatMap(\.windowIDs) == [99])

        // Explicitly removing 99 clears awayTiles too
        state.removeWindow(99, from: 1)
        #expect(state.workspace(for: 1).awayTiles.isEmpty)
    }
}
