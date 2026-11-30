import Foundation

/// Per-display workspace configuration, tile-stack slots, multi-Space preservation, and split weights.
public struct DisplayWorkspace: Codable, Equatable, Sendable {
    public var displayID: DisplayID
    public var layoutMode: LayoutMode
    public var maxTiles: Int
    public var tiles: [TileSlot]
    public var floatingOverflowIDs: [WindowID]
    public var awayTiles: [TileSlot]
    public var awayFloatingOverflowIDs: [WindowID]
    public var awayZoomedWindowIDs: Set<WindowID>
    public var splitWeights: SplitWeights
    public var zoomedWindowID: WindowID?

    public init(
        displayID: DisplayID,
        layoutMode: LayoutMode = .grid,
        maxTiles: Int = 3,
        tiles: [TileSlot] = [],
        floatingOverflowIDs: [WindowID] = [],
        awayTiles: [TileSlot] = [],
        awayFloatingOverflowIDs: [WindowID] = [],
        awayZoomedWindowIDs: Set<WindowID> = [],
        splitWeights: SplitWeights = SplitWeights(),
        zoomedWindowID: WindowID? = nil
    ) {
        self.displayID = displayID
        self.layoutMode = layoutMode
        self.maxTiles = min(5, max(1, maxTiles))
        self.tiles = tiles
        self.floatingOverflowIDs = floatingOverflowIDs
        self.awayTiles = awayTiles
        self.awayFloatingOverflowIDs = awayFloatingOverflowIDs
        self.awayZoomedWindowIDs = awayZoomedWindowIDs
        self.splitWeights = splitWeights
        self.zoomedWindowID = zoomedWindowID
    }

    public var orderedWindowIDs: [WindowID] {
        tiles.map(\.activeWindowID)
    }

    public var allManagedWindowIDs: [WindowID] {
        tiles.flatMap(\.windowIDs) + floatingOverflowIDs
    }

    public func slot(containing windowID: WindowID) -> (index: Int, slot: TileSlot)? {
        for (idx, slot) in tiles.enumerated() where slot.contains(windowID) {
            return (idx, slot)
        }
        return nil
    }
}

/// Manages per-display tile-stack workspaces, multi-Space away preservation, split weights, and zoom state.
public struct WorkspaceState: Sendable {
    public private(set) var workspaces: [DisplayID: DisplayWorkspace]
    public private(set) var tempFloatingIDs: Set<WindowID>
    public var defaultLayoutMode: LayoutMode
    public var defaultMaxTiles: Int

    public init(
        defaultLayoutMode: LayoutMode = .grid,
        defaultMaxTiles: Int = 3,
        initialLayouts: [DisplayID: LayoutMode] = [:]
    ) {
        self.defaultLayoutMode = defaultLayoutMode
        self.defaultMaxTiles = min(5, max(1, defaultMaxTiles))
        self.tempFloatingIDs = []
        var map: [DisplayID: DisplayWorkspace] = [:]
        for (displayID, mode) in initialLayouts {
            map[displayID] = DisplayWorkspace(
                displayID: displayID,
                layoutMode: mode,
                maxTiles: self.defaultMaxTiles
            )
        }
        self.workspaces = map
    }

    public mutating func workspace(for displayID: DisplayID) -> DisplayWorkspace {
        if let existing = workspaces[displayID] {
            return existing
        }
        let created = DisplayWorkspace(
            displayID: displayID,
            layoutMode: defaultLayoutMode,
            maxTiles: defaultMaxTiles
        )
        workspaces[displayID] = created
        return created
    }

    public mutating func setLayout(_ mode: LayoutMode, for displayID: DisplayID) {
        var ws = workspace(for: displayID)
        ws.layoutMode = mode
        workspaces[displayID] = ws
    }

    public mutating func setMaxTiles(_ limit: Int, for displayID: DisplayID) {
        var ws = workspace(for: displayID)
        ws.maxTiles = min(5, max(1, limit))
        workspaces[displayID] = ws
    }

    public mutating func setSplitWeights(_ weights: SplitWeights, for displayID: DisplayID) {
        var ws = workspace(for: displayID)
        ws.splitWeights = weights
        workspaces[displayID] = ws
    }

    public mutating func resetSplitWeights(for displayID: DisplayID, defaultSideRatio: Double = 0.58) {
        var ws = workspace(for: displayID)
        ws.splitWeights = SplitWeights(sideMainRatio: defaultSideRatio)
        workspaces[displayID] = ws
    }

    /// Reconciles visible tileable window IDs for a display while preserving off-Space windows and manual stacks.
    @discardableResult
    public mutating func reconcile(
        tileableWindowIDs: [WindowID],
        for displayID: DisplayID,
        config: TilingConfig = TilingConfig(),
        allLiveWindowIDs: Set<WindowID>? = nil,
        onScreenWindowIDs: Set<WindowID>? = nil
    ) -> [WindowID] {
        let visibleSet = Set(tileableWindowIDs)
        let totalLiveSet = allLiveWindowIDs ?? visibleSet
        var ws = workspace(for: displayID)
        let limit = min(5, max(1, ws.maxTiles))

        let isOffSpace: (WindowID) -> Bool = { id in
            guard totalLiveSet.contains(id) else { return false }
            if let onScreenWindowIDs {
                return !onScreenWindowIDs.contains(id)
            }
            return !visibleSet.contains(id)
        }
        let shouldRetainInAway: (WindowID) -> Bool = { id in
            guard totalLiveSet.contains(id) else { return false }
            if visibleSet.contains(id) { return true }
            if let onScreenWindowIDs, onScreenWindowIDs.contains(id) {
                return false
            }
            return true
        }

        // 1. Prune closed windows (or windows moved onto another screen) and park off-Space windows into awayTiles.
        var activeTiles: [TileSlot] = []
        var updatedAwayTiles: [TileSlot] = []

        for awaySlot in ws.awayTiles {
            let stillLive = awaySlot.windowIDs.filter { shouldRetainInAway($0) }
            guard !stillLive.isEmpty else { continue }
            updatedAwayTiles.append(
                TileSlot(
                    windowIDs: stillLive,
                    activeWindowID: awaySlot.activeWindowID,
                    isManuallyStacked: awaySlot.isManuallyStacked && stillLive.count > 1
                )
            )
        }

        for slot in ws.tiles {
            let onSpace = slot.windowIDs.filter { visibleSet.contains($0) }
            let offSpaceAlive = slot.windowIDs.filter { !visibleSet.contains($0) && isOffSpace($0) }
            if !onSpace.isEmpty {
                activeTiles.append(
                    TileSlot(
                        windowIDs: onSpace,
                        activeWindowID: slot.activeWindowID,
                        isManuallyStacked: slot.isManuallyStacked && onSpace.count > 1
                    )
                )
            }
            if !offSpaceAlive.isEmpty {
                updatedAwayTiles.append(
                    TileSlot(
                        windowIDs: offSpaceAlive,
                        activeWindowID: slot.activeWindowID,
                        isManuallyStacked: slot.isManuallyStacked && offSpaceAlive.count > 1
                    )
                )
            }
        }

        let offSpaceFloats = ws.floatingOverflowIDs.filter { !visibleSet.contains($0) && isOffSpace($0) }
        ws.awayFloatingOverflowIDs = (ws.awayFloatingOverflowIDs.filter { shouldRetainInAway($0) }) + offSpaceFloats
        ws.floatingOverflowIDs = ws.floatingOverflowIDs.filter { visibleSet.contains($0) }

        if let zoomed = ws.zoomedWindowID, !visibleSet.contains(zoomed) {
            ws.zoomedWindowID = nil
            if isOffSpace(zoomed) {
                ws.awayZoomedWindowIDs.insert(zoomed)
            }
        }
        ws.awayZoomedWindowIDs = Set(ws.awayZoomedWindowIDs.filter { shouldRetainInAway($0) })

        // 2. Restore any windows returning from another macOS Space back into their preserved slots.
        var remainingAwayTiles: [TileSlot] = []
        for awaySlot in updatedAwayTiles {
            let returning = awaySlot.windowIDs.filter { visibleSet.contains($0) }
            let stillAway = awaySlot.windowIDs.filter { !visibleSet.contains($0) }
            if !returning.isEmpty {
                let alreadyActive = Set(activeTiles.flatMap(\.windowIDs))
                let deduped = returning.filter { !alreadyActive.contains($0) }
                if !deduped.isEmpty {
                    activeTiles.append(
                        TileSlot(
                            windowIDs: deduped,
                            activeWindowID: awaySlot.activeWindowID,
                            isManuallyStacked: awaySlot.isManuallyStacked && deduped.count > 1
                        )
                    )
                }
            }
            if !stillAway.isEmpty {
                remainingAwayTiles.append(
                    TileSlot(
                        windowIDs: stillAway,
                        activeWindowID: awaySlot.activeWindowID,
                        isManuallyStacked: awaySlot.isManuallyStacked && stillAway.count > 1
                    )
                )
            }
        }
        ws.awayTiles = remainingAwayTiles
        ws.tiles = activeTiles

        let returningFloats = ws.awayFloatingOverflowIDs.filter { visibleSet.contains($0) }
        ws.awayFloatingOverflowIDs.removeAll { visibleSet.contains($0) }
        for id in returningFloats where !ws.floatingOverflowIDs.contains(id) {
            ws.floatingOverflowIDs.append(id)
        }

        if ws.zoomedWindowID == nil,
           let restoredZoom = ws.awayZoomedWindowIDs.first(where: { visibleSet.contains($0) })
        {
            ws.zoomedWindowID = restoredZoom
            ws.awayZoomedWindowIDs.remove(restoredZoom)
        }

        // 3. Insert genuinely brand-new windows on this Space.
        let existingSet = Set(ws.allManagedWindowIDs)
        let newIDs = tileableWindowIDs.filter { !existingSet.contains($0) }

        for newID in newIDs {
            if ws.tiles.count < limit {
                let slot = TileSlot(windowIDs: [newID], activeWindowID: newID)
                switch config.newWindowPlacement {
                case .mainTile:
                    ws.tiles.insert(slot, at: 0)
                case .lastTile:
                    ws.tiles.append(slot)
                }
            } else {
                switch config.fullScreenBehavior {
                case .stack:
                    switch config.newWindowPlacement {
                    case .mainTile:
                        ws.tiles.insert(TileSlot(windowIDs: [newID], activeWindowID: newID), at: 0)
                        foldTrailingTiles(into: &ws, limit: limit, behavior: .stack)
                    case .lastTile:
                        let lastIdx = ws.tiles.count - 1
                        ws.tiles[lastIdx].push(newID, makeActive: true)
                    }
                case .floatCenter:
                    ws.floatingOverflowIDs.append(newID)
                }
            }
        }

        // 4. Enforce maxTiles if user reduced the limit or restored extra slots.
        if ws.tiles.count > limit {
            foldTrailingTiles(into: &ws, limit: limit, behavior: config.fullScreenBehavior)
        }

        // 5. Promote waiting overflow windows when tiles < limit (never split manually stacked tiles).
        while ws.tiles.count < limit {
            if !ws.floatingOverflowIDs.isEmpty {
                let promoted = ws.floatingOverflowIDs.removeFirst()
                ws.tiles.append(TileSlot(windowIDs: [promoted], activeWindowID: promoted))
                continue
            }

            if let donorIndex = ws.tiles.lastIndex(where: { $0.count > 1 && !$0.isManuallyStacked }) {
                var donor = ws.tiles[donorIndex]
                if let candidate = donor.windowIDs.first(where: { $0 != donor.activeWindowID }) {
                    donor.remove(candidate)
                    ws.tiles[donorIndex] = donor
                    ws.tiles.append(TileSlot(windowIDs: [candidate], activeWindowID: candidate))
                    continue
                }
            }
            break
        }

        workspaces[displayID] = ws
        return ws.orderedWindowIDs
    }

    public mutating func pruneClosedWindows(liveWindowIDs: Set<WindowID>) {
        tempFloatingIDs = tempFloatingIDs.intersection(liveWindowIDs)
        for displayID in Array(workspaces.keys) {
            guard var ws = workspaces[displayID] else { continue }
            ws.tiles = pruneSlots(ws.tiles, keeping: liveWindowIDs)
            ws.awayTiles = pruneSlots(ws.awayTiles, keeping: liveWindowIDs)
            ws.floatingOverflowIDs.removeAll { !liveWindowIDs.contains($0) }
            ws.awayFloatingOverflowIDs.removeAll { !liveWindowIDs.contains($0) }
            if let zoomed = ws.zoomedWindowID, !liveWindowIDs.contains(zoomed) {
                ws.zoomedWindowID = nil
            }
            ws.awayZoomedWindowIDs = ws.awayZoomedWindowIDs.intersection(liveWindowIDs)
            workspaces[displayID] = ws
        }
    }

    @discardableResult
    public mutating func toggleTempFloat(_ windowID: WindowID) -> Bool {
        if tempFloatingIDs.contains(windowID) {
            tempFloatingIDs.remove(windowID)
            return false
        } else {
            tempFloatingIDs.insert(windowID)
            return true
        }
    }

    public func slotIndex(containing windowID: WindowID, on displayID: DisplayID) -> Int? {
        workspaces[displayID]?.slot(containing: windowID)?.index
    }

    public mutating func activateWindow(_ windowID: WindowID, on displayID: DisplayID) {
        var ws = workspace(for: displayID)
        guard let (index, _) = ws.slot(containing: windowID) else { return }
        ws.tiles[index].activate(windowID)
        workspaces[displayID] = ws
    }

    /// Swaps ONLY the two single windows (`a` and `b`), leaving any stacked siblings in their original tiles.
    public mutating func swapWindows(_ a: WindowID, _ b: WindowID, on displayID: DisplayID) {
        guard a != b else { return }
        var ws = workspace(for: displayID)
        guard let (idxA, _) = ws.slot(containing: a),
              let (idxB, _) = ws.slot(containing: b),
              idxA != idxB,
              let posA = ws.tiles[idxA].windowIDs.firstIndex(of: a),
              let posB = ws.tiles[idxB].windowIDs.firstIndex(of: b)
        else { return }

        ws.tiles[idxA].windowIDs[posA] = b
        ws.tiles[idxA].activeWindowID = b
        ws.tiles[idxB].windowIDs[posB] = a
        ws.tiles[idxB].activeWindowID = a
        workspaces[displayID] = ws
    }

    /// Swaps ONLY `windowID` with the active window of `targetSlot`, leaving stacked siblings untouched.
    public mutating func swapWindow(_ windowID: WindowID, withTile targetSlot: Int, on displayID: DisplayID) {
        var ws = workspace(for: displayID)
        guard let (sourceSlot, _) = ws.slot(containing: windowID),
              ws.tiles.indices.contains(targetSlot),
              sourceSlot != targetSlot
        else { return }

        let targetActiveID = ws.tiles[targetSlot].activeWindowID
        guard let sourcePos = ws.tiles[sourceSlot].windowIDs.firstIndex(of: windowID),
              let targetPos = ws.tiles[targetSlot].windowIDs.firstIndex(of: targetActiveID)
        else { return }

        ws.tiles[sourceSlot].windowIDs[sourcePos] = targetActiveID
        ws.tiles[sourceSlot].activeWindowID = targetActiveID
        ws.tiles[targetSlot].windowIDs[targetPos] = windowID
        ws.tiles[targetSlot].activeWindowID = windowID
        workspaces[displayID] = ws
    }

    /// Swaps `sourceWindowID` on `sourceDisplay` with the active window of `targetSlot` on `targetDisplay`.
    /// Returns the swapped target window ID if swap succeeded.
    @discardableResult
    public mutating func swapWindowsAcrossDisplays(
        sourceWindowID: WindowID,
        sourceDisplay: DisplayID,
        targetDisplay: DisplayID,
        targetSlot: Int
    ) -> WindowID? {
        guard sourceDisplay != targetDisplay else {
            swapWindow(sourceWindowID, withTile: targetSlot, on: sourceDisplay)
            return nil
        }

        var src = workspace(for: sourceDisplay)
        var dst = workspace(for: targetDisplay)
        guard let (srcSlotIdx, _) = src.slot(containing: sourceWindowID),
              dst.tiles.indices.contains(targetSlot),
              let srcPos = src.tiles[srcSlotIdx].windowIDs.firstIndex(of: sourceWindowID)
        else {
            return nil
        }

        let targetWindowID = dst.tiles[targetSlot].activeWindowID
        guard let dstPos = dst.tiles[targetSlot].windowIDs.firstIndex(of: targetWindowID) else {
            return nil
        }

        src.tiles[srcSlotIdx].windowIDs[srcPos] = targetWindowID
        src.tiles[srcSlotIdx].activeWindowID = targetWindowID
        dst.tiles[targetSlot].windowIDs[dstPos] = sourceWindowID
        dst.tiles[targetSlot].activeWindowID = sourceWindowID

        if src.zoomedWindowID == sourceWindowID { src.zoomedWindowID = nil }
        if dst.zoomedWindowID == targetWindowID { dst.zoomedWindowID = nil }

        workspaces[sourceDisplay] = src
        workspaces[targetDisplay] = dst
        return targetWindowID
    }

    /// Moves ONLY `windowID` into `targetSlot`'s stack and marks the target tile as manually stacked.
    public mutating func stackWindow(_ windowID: WindowID, ontoTile targetSlot: Int, on displayID: DisplayID) {
        var ws = workspace(for: displayID)
        guard ws.tiles.indices.contains(targetSlot) else { return }
        if let (sourceSlot, _) = ws.slot(containing: windowID), sourceSlot == targetSlot {
            ws.tiles[targetSlot].activate(windowID)
            workspaces[displayID] = ws
            return
        }

        ws.floatingOverflowIDs.removeAll { $0 == windowID }

        var adjustedTarget = targetSlot
        if let (sourceSlot, _) = ws.slot(containing: windowID) {
            var source = ws.tiles[sourceSlot]
            let stillNonEmpty = source.remove(windowID)
            if stillNonEmpty {
                ws.tiles[sourceSlot] = source
            } else {
                ws.tiles.remove(at: sourceSlot)
                if sourceSlot < adjustedTarget {
                    adjustedTarget -= 1
                }
            }
        }

        guard ws.tiles.indices.contains(adjustedTarget) else { return }
        ws.tiles[adjustedTarget].push(windowID, makeActive: true)
        ws.tiles[adjustedTarget].isManuallyStacked = ws.tiles[adjustedTarget].count > 1
        workspaces[displayID] = ws
    }

    /// Splits `windowID` out of a stacked tile into its own standalone slot when capacity allows.
    @discardableResult
    public mutating func unstackWindow(
        _ windowID: WindowID,
        on displayID: DisplayID,
        insertAt: Int? = nil
    ) -> Bool {
        var ws = workspace(for: displayID)
        let limit = min(5, max(1, ws.maxTiles))
        guard ws.tiles.count < limit,
              let (sourceSlot, _) = ws.slot(containing: windowID),
              ws.tiles[sourceSlot].count > 1
        else {
            return false
        }

        var source = ws.tiles[sourceSlot]
        source.remove(windowID)
        ws.tiles[sourceSlot] = source

        let targetIndex = insertAt.map { min(ws.tiles.count, max(0, $0)) } ?? (sourceSlot + 1)
        let newSlot = TileSlot(windowIDs: [windowID], activeWindowID: windowID)
        ws.tiles.insert(newSlot, at: targetIndex)
        workspaces[displayID] = ws
        return true
    }

    /// Removes `windowID` from active and away slots on `displayID` (e.g., when moved to a free-mode display).
    public mutating func removeWindow(_ windowID: WindowID, from displayID: DisplayID) {
        var ws = workspace(for: displayID)
        ws.tiles = removing(windowID, from: ws.tiles)
        ws.awayTiles = removing(windowID, from: ws.awayTiles)
        ws.floatingOverflowIDs.removeAll { $0 == windowID }
        ws.awayFloatingOverflowIDs.removeAll { $0 == windowID }
        if ws.zoomedWindowID == windowID {
            ws.zoomedWindowID = nil
        }
        ws.awayZoomedWindowIDs.remove(windowID)
        workspaces[displayID] = ws
    }

    /// Applies resolved setup slots onto `displayID` and clears any claimed windows from other displays.
    public mutating func applySetupSlots(_ slots: [TileSlot], for displayID: DisplayID) {
        let claimedIDs = Set(slots.flatMap(\.windowIDs))
        if !claimedIDs.isEmpty {
            for key in Array(workspaces.keys) where key != displayID {
                guard var other = workspaces[key] else { continue }
                for id in claimedIDs {
                    other.tiles = removing(id, from: other.tiles)
                    other.awayTiles = removing(id, from: other.awayTiles)
                    other.floatingOverflowIDs.removeAll { $0 == id }
                    other.awayFloatingOverflowIDs.removeAll { $0 == id }
                    if other.zoomedWindowID == id {
                        other.zoomedWindowID = nil
                    }
                    other.awayZoomedWindowIDs.remove(id)
                }
                workspaces[key] = other
            }
        }

        var ws = workspace(for: displayID)
        ws.tiles = slots
        ws.zoomedWindowID = nil
        ws.floatingOverflowIDs.removeAll { claimedIDs.contains($0) }
        for id in claimedIDs {
            ws.awayTiles = removing(id, from: ws.awayTiles)
            ws.awayFloatingOverflowIDs.removeAll { $0 == id }
            ws.awayZoomedWindowIDs.remove(id)
        }
        workspaces[displayID] = ws
    }

    /// Places a newly launched window for a pending setup target into its preferred slot on `displayID`.
    public mutating func placeWindow(
        _ windowID: WindowID,
        on displayID: DisplayID,
        preferredSlot: Int,
        stackIfOccupied: Bool,
        makeActive: Bool,
        config: TilingConfig
    ) {
        for key in Array(workspaces.keys) {
            removeWindow(windowID, from: key)
        }

        var ws = workspace(for: displayID)
        let limit = min(5, max(1, ws.maxTiles))
        let clampedIndex = max(0, preferredSlot)

        if ws.tiles.isEmpty {
            ws.tiles = [TileSlot(windowIDs: [windowID], activeWindowID: windowID)]
        } else if ws.tiles.count < limit && !stackIfOccupied {
            let insertIndex = min(clampedIndex, ws.tiles.count)
            ws.tiles.insert(TileSlot(windowIDs: [windowID], activeWindowID: windowID), at: insertIndex)
        } else if clampedIndex < ws.tiles.count {
            ws.tiles[clampedIndex].push(windowID, makeActive: makeActive)
            ws.tiles[clampedIndex].isManuallyStacked = ws.tiles[clampedIndex].count > 1
        } else if ws.tiles.count < limit {
            ws.tiles.append(TileSlot(windowIDs: [windowID], activeWindowID: windowID))
        } else {
            switch config.fullScreenBehavior {
            case .stack:
                let tailIdx = ws.tiles.count - 1
                ws.tiles[tailIdx].push(windowID, makeActive: makeActive)
                ws.tiles[tailIdx].isManuallyStacked = ws.tiles[tailIdx].count > 1
            case .floatCenter:
                ws.floatingOverflowIDs.append(windowID)
            }
        }
        workspaces[displayID] = ws
    }

    private func removing(_ windowID: WindowID, from slots: [TileSlot]) -> [TileSlot] {
        slots.compactMap { slot in
            var copy = slot
            return copy.remove(windowID) ? copy : nil
        }
    }

    @discardableResult
    public mutating func cycleStack(for windowID: WindowID, delta: Int, on displayID: DisplayID) -> WindowID? {
        var ws = workspace(for: displayID)
        guard let (idx, _) = ws.slot(containing: windowID), ws.tiles[idx].count > 1 else {
            return nil
        }
        let next = ws.tiles[idx].cycle(delta: delta)
        workspaces[displayID] = ws
        return next
    }

    public mutating func promoteToMain(_ windowID: WindowID, on displayID: DisplayID) {
        var ws = workspace(for: displayID)
        if let (idx, _) = ws.slot(containing: windowID) {
            ws.tiles[idx].activate(windowID)
            if idx > 0 {
                let slot = ws.tiles.remove(at: idx)
                ws.tiles.insert(slot, at: 0)
            }
            workspaces[displayID] = ws
            return
        }

        if let floatIdx = ws.floatingOverflowIDs.firstIndex(of: windowID) {
            ws.floatingOverflowIDs.remove(at: floatIdx)
            ws.tiles.insert(TileSlot(windowIDs: [windowID], activeWindowID: windowID), at: 0)
            let limit = min(5, max(1, ws.maxTiles))
            if ws.tiles.count > limit {
                foldTrailingTiles(into: &ws, limit: limit, behavior: .stack)
            }
            workspaces[displayID] = ws
        }
    }

    @discardableResult
    public mutating func toggleZoom(_ windowID: WindowID, on displayID: DisplayID) -> Bool {
        var ws = workspace(for: displayID)
        if ws.zoomedWindowID == windowID {
            ws.zoomedWindowID = nil
            workspaces[displayID] = ws
            return false
        } else {
            ws.zoomedWindowID = windowID
            if let (idx, _) = ws.slot(containing: windowID) {
                ws.tiles[idx].activate(windowID)
            }
            workspaces[displayID] = ws
            return true
        }
    }

    public mutating func moveWindow(
        _ windowID: WindowID,
        from sourceDisplay: DisplayID,
        to targetDisplay: DisplayID,
        targetSlot: Int?,
        stack: Bool,
        config: TilingConfig
    ) {
        for key in Array(workspaces.keys) {
            guard var other = workspaces[key] else { continue }
            other.awayTiles = removing(windowID, from: other.awayTiles)
            other.awayFloatingOverflowIDs.removeAll { $0 == windowID }
            other.awayZoomedWindowIDs.remove(windowID)
            workspaces[key] = other
        }

        var src = workspace(for: sourceDisplay)
        src.floatingOverflowIDs.removeAll { $0 == windowID }
        if src.zoomedWindowID == windowID {
            src.zoomedWindowID = nil
        }
        src.tiles = removing(windowID, from: src.tiles)
        workspaces[sourceDisplay] = src

        if sourceDisplay == targetDisplay, let targetSlot {
            if stack {
                stackWindow(windowID, ontoTile: targetSlot, on: targetDisplay)
            } else {
                swapWindow(windowID, withTile: targetSlot, on: targetDisplay)
            }
            return
        }

        var dst = workspace(for: targetDisplay)
        let limit = min(5, max(1, dst.maxTiles))

        if stack, let targetSlot, dst.tiles.indices.contains(targetSlot) {
            dst.tiles[targetSlot].push(windowID, makeActive: true)
            dst.tiles[targetSlot].isManuallyStacked = dst.tiles[targetSlot].count > 1
            workspaces[targetDisplay] = dst
            return
        }

        if dst.tiles.count < limit {
            let newSlot = TileSlot(windowIDs: [windowID], activeWindowID: windowID)
            if let targetSlot, targetSlot >= 0, targetSlot <= dst.tiles.count {
                dst.tiles.insert(newSlot, at: targetSlot)
            } else {
                dst.tiles.append(newSlot)
            }
        } else if let targetSlot, dst.tiles.indices.contains(targetSlot) {
            dst.tiles[targetSlot].push(windowID, makeActive: true)
            dst.tiles[targetSlot].isManuallyStacked = dst.tiles[targetSlot].count > 1
        } else {
            switch config.fullScreenBehavior {
            case .stack:
                dst.tiles[limit - 1].push(windowID, makeActive: true)
            case .floatCenter:
                dst.floatingOverflowIDs.append(windowID)
            }
        }
        workspaces[targetDisplay] = dst
    }

    private func pruneSlots(_ slots: [TileSlot], keeping liveWindowIDs: Set<WindowID>) -> [TileSlot] {
        slots.compactMap { slot in
            var copy = slot
            copy.windowIDs.removeAll { !liveWindowIDs.contains($0) }
            guard !copy.windowIDs.isEmpty else { return nil }
            if !copy.windowIDs.contains(copy.activeWindowID), let last = copy.windowIDs.last {
                copy.activeWindowID = last
            }
            if copy.windowIDs.count <= 1 {
                copy.isManuallyStacked = false
            }
            return copy
        }
    }

    private func foldTrailingTiles(
        into ws: inout DisplayWorkspace,
        limit: Int,
        behavior: FullScreenBehavior
    ) {
        while ws.tiles.count > limit {
            let extra = ws.tiles.removeLast()
            switch behavior {
            case .stack:
                guard !ws.tiles.isEmpty else { continue }
                let targetIdx = ws.tiles.count - 1
                for id in extra.windowIDs {
                    ws.tiles[targetIdx].push(id, makeActive: false)
                }
            case .floatCenter:
                ws.floatingOverflowIDs.append(contentsOf: extra.windowIDs)
            }
        }
    }
}
