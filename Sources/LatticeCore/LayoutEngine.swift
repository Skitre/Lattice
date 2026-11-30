import Foundation

/// Computes screen-aware tiling presets and deterministic non-overlapping frames (top-left origin).
public enum LayoutEngine {
    public static func screenFormFactor(for bounds: Rect) -> ScreenFormFactor {
        if bounds.height > bounds.width {
            return .portrait
        }
        if bounds.width / max(1, bounds.height) >= 2.0 || bounds.width >= 2200 {
            return .ultrawide
        }
        return .standard
    }

    public static func supportedTileRange(for mode: LayoutMode, bounds: Rect) -> ClosedRange<Int> {
        if mode == .free { return 1...1 }
        let formFactor = screenFormFactor(for: bounds)
        switch formFactor {
        case .portrait:
            switch mode {
            case .grid: return 1...3
            case .columns, .rows: return 1...4
            case .side: return 1...5
            case .free: return 1...1
            }
        case .ultrawide:
            switch mode {
            case .grid, .columns: return 1...4
            case .rows: return 1...3
            case .side: return 1...5
            case .free: return 1...1
            }
        case .standard:
            switch mode {
            case .grid: return 1...4
            case .columns: return bounds.width >= 1800 ? 1...4 : 1...3
            case .rows: return bounds.height >= 1050 ? 1...3 : 1...2
            case .side: return 1...4
            case .free: return 1...1
            }
        }
    }

    public static func presetSummary(mode: LayoutMode, tileCount: Int, bounds: Rect) -> String {
        if mode == .free {
            return "自由手动调整，不自动平铺"
        }
        let count = max(1, tileCount)
        let form = screenFormFactor(for: bounds)
        if count == 1 {
            return "单窗铺满"
        }

        switch mode {
        case .grid:
            switch (form, count) {
            case (.portrait, 2): return "上下 2 格"
            case (.portrait, 3): return "上 1 大 + 下 2 并排"
            case (_, 2): return "左右 2 格"
            case (_, 3): return "左 1 大 + 右 2 叠放"
            case (_, 4): return "2×2 四宫格"
            default: return "\(count) 格网格"
            }
        case .columns:
            if form == .portrait {
                return "竖屏自动折为 \(count) 行"
            }
            return "\(count) 栏并排"
        case .rows:
            return "\(count) 行上下排列"
        case .side:
            switch form {
            case .portrait:
                return "上主窗 + 下方 \(count - 1) 窗"
            case .ultrawide:
                if count >= 3 {
                    return "双主窗 + 右侧 \(count - 2) 窗"
                }
                return "左右 2 窗"
            case .standard:
                return "左主窗 + 右侧 \(count - 1) 窗"
            }
        case .free:
            return "自由手动调整，不自动平铺"
        }
    }

    /// Portrait screens fold `.columns` into `.rows`; `.grid` and `.side` keep dedicated portrait presets.
    public static func effectiveLayoutMode(_ mode: LayoutMode, for bounds: Rect) -> LayoutMode {
        if screenFormFactor(for: bounds) == .portrait && mode == .columns {
            return .rows
        }
        return mode
    }

    /// Generates normalized `[0, 1] x [0, 1]` preview tile rects for rendering layout thumbnails.
    public static func previewRects(
        mode: LayoutMode,
        tileCount: Int,
        bounds: Rect,
        sideMainRatio: Double = 0.58
    ) -> [Rect] {
        if mode == .free {
            return [
                Rect(x: 0.12, y: 0.14, width: 0.52, height: 0.56),
                Rect(x: 0.38, y: 0.30, width: 0.48, height: 0.54),
            ]
        }
        let count = max(1, tileCount)
        let w = bounds.width > 10 ? bounds.width : 1600
        let h = bounds.height > 10 ? bounds.height : 1000
        let virtualBounds = Rect(x: 0, y: 0, width: w, height: h)
        let pad = min(w, h) * 0.05
        let gap = min(w, h) * 0.045
        let inner = virtualBounds.insetBy(dx: pad, dy: pad)
        let effective = effectiveLayoutMode(mode, for: inner)
        let formFactor = screenFormFactor(for: virtualBounds)

        let rects = tryLayoutRects(
            minSizes: Array(repeating: Size.zero, count: count),
            inner: inner,
            mode: effective,
            formFactor: formFactor,
            gap: gap,
            weights: SplitWeights(sideMainRatio: sideMainRatio),
            defaultSideRatio: sideMainRatio,
            enforceMinSize: false
        ) ?? [inner]

        return rects.map { rect in
            Rect(
                x: rect.x / w,
                y: rect.y / h,
                width: rect.width / w,
                height: rect.height / h
            )
        }
    }

    /// Computes tile frames, stacked window rects, stack badges, and centered floats for a `DisplayWorkspace`.
    public static func computeWorkspaceLayout(
        workspace: DisplayWorkspace,
        windowLookup: [WindowID: ManagedWindow],
        bounds: Rect,
        config: TilingConfig
    ) -> LayoutResult {
        if workspace.layoutMode == .free {
            return LayoutResult()
        }
        let padding = max(0, config.outerPadding)
        let inner = bounds.insetBy(dx: padding, dy: padding)
        guard inner.width > 1, inner.height > 1 else {
            return LayoutResult(overflowWindowIDs: workspace.allManagedWindowIDs)
        }

        let formFactor = screenFormFactor(for: bounds)
        let effectiveMode = effectiveLayoutMode(workspace.layoutMode, for: bounds)
        let activeSlots = workspace.tiles
        var frames: [WindowID: Rect] = [:]
        var stackBadges: [WindowID: TileStackBadge] = [:]
        var overflowIDs: [WindowID] = []
        var centeredFloats = workspace.floatingOverflowIDs
        var resolvedTileFrames: [Rect] = []

        if !activeSlots.isEmpty {
            var activeCount = activeSlots.count
            var extraSlots: [TileSlot] = []

            while activeCount >= 1 {
                let subset = Array(activeSlots.prefix(activeCount))
                let minSizes = subset.map { slot -> Size in
                    guard config.respectMinimumSizes else { return .zero }
                    let maxW = slot.windowIDs.compactMap { windowLookup[$0]?.knownMinSize?.width }.max() ?? 0
                    let maxH = slot.windowIDs.compactMap { windowLookup[$0]?.knownMinSize?.height }.max() ?? 0
                    return Size(width: maxW, height: maxH)
                }

                if let tileRects = tryLayoutRects(
                    minSizes: minSizes,
                    inner: inner,
                    mode: effectiveMode,
                    formFactor: formFactor,
                    gap: max(0, config.windowGap),
                    weights: workspace.splitWeights,
                    defaultSideRatio: config.sideMainRatio,
                    enforceMinSize: config.respectMinimumSizes
                ) {
                    resolvedTileFrames = tileRects
                    break
                }

                if activeCount == 1 {
                    resolvedTileFrames = [inner.rounded()]
                    break
                }

                extraSlots.insert(activeSlots[activeCount - 1], at: 0)
                activeCount -= 1
            }

            var finalSlots = Array(activeSlots.prefix(resolvedTileFrames.count))
            for extra in extraSlots {
                switch config.fullScreenBehavior {
                case .stack:
                    if !finalSlots.isEmpty {
                        let lastIdx = finalSlots.count - 1
                        for id in extra.windowIDs {
                            finalSlots[lastIdx].push(id, makeActive: false)
                        }
                    } else {
                        overflowIDs.append(contentsOf: extra.windowIDs)
                    }
                case .floatCenter:
                    centeredFloats.append(contentsOf: extra.windowIDs)
                }
            }

            for (slotIndex, slot) in finalSlots.enumerated() where resolvedTileFrames.indices.contains(slotIndex) {
                let rect = resolvedTileFrames[slotIndex]
                for id in slot.windowIDs {
                    frames[id] = rect
                }
                if slot.count > 1 {
                    let badge = TileStackBadge(
                        slotIndex: slotIndex,
                        activeIndex: slot.activeIndex,
                        totalCount: slot.count,
                        windowIDs: slot.windowIDs
                    )
                    for id in slot.windowIDs {
                        stackBadges[id] = badge
                    }
                }
            }
        }

        if !centeredFloats.isEmpty {
            let floatRect = centeredRect(in: inner)
            for id in centeredFloats {
                frames[id] = floatRect
            }
        }

        if let zoomedID = workspace.zoomedWindowID, windowLookup[zoomedID] != nil {
            frames[zoomedID] = inner.rounded()
        }

        return LayoutResult(
            frames: frames,
            tileFrames: resolvedTileFrames,
            centeredFloatWindowIDs: centeredFloats,
            overflowWindowIDs: overflowIDs,
            stackBadges: stackBadges
        )
    }

    /// Backwards-compatible flat window list layout API.
    public static func computeLayout(
        windows: [ManagedWindow],
        bounds: Rect,
        mode: LayoutMode,
        config: TilingConfig
    ) -> LayoutResult {
        guard !windows.isEmpty, mode != .free else { return LayoutResult() }
        let padding = max(0, config.outerPadding)
        let inner = bounds.insetBy(dx: padding, dy: padding)
        guard inner.width > 1, inner.height > 1 else {
            return LayoutResult(overflowWindowIDs: windows.map(\.id))
        }

        let formFactor = screenFormFactor(for: bounds)
        let effective = effectiveLayoutMode(mode, for: bounds)
        var overflow: [WindowID] = []
        var activeCount = windows.count
        let weights = SplitWeights(sideMainRatio: config.sideMainRatio)

        while activeCount >= 1 {
            let subset = Array(windows.prefix(activeCount))
            let minSizes = subset.map { $0.knownMinSize ?? .zero }
            if let rects = tryLayoutRects(
                minSizes: minSizes,
                inner: inner,
                mode: effective,
                formFactor: formFactor,
                gap: max(0, config.windowGap),
                weights: weights,
                defaultSideRatio: config.sideMainRatio,
                enforceMinSize: config.respectMinimumSizes
            ) {
                var frames: [WindowID: Rect] = [:]
                for (idx, win) in subset.enumerated() {
                    frames[win.id] = rects[idx]
                }
                return LayoutResult(frames: frames, tileFrames: rects, overflowWindowIDs: overflow)
            }

            if activeCount == 1 {
                let fallback = [subset[0].id: inner.rounded()]
                return LayoutResult(frames: fallback, tileFrames: [inner.rounded()], overflowWindowIDs: overflow)
            }

            overflow.insert(windows[activeCount - 1].id, at: 0)
            activeCount -= 1
        }

        return LayoutResult(overflowWindowIDs: windows.map(\.id))
    }

    /// Finds the neighboring tile index in the given cardinal direction.
    public static func neighborTileIndex(
        from index: Int,
        direction: Direction,
        tileFrames: [Rect]
    ) -> Int? {
        guard tileFrames.indices.contains(index), tileFrames.count > 1 else { return nil }
        let origin = tileFrames[index]

        var alignedCandidates: [(idx: Int, primaryDist: Double, secondaryDist: Double)] = []
        var fallbackCandidates: [(idx: Int, primaryDist: Double, secondaryDist: Double)] = []

        for (idx, candidate) in tileFrames.enumerated() where idx != index {
            let primaryDist: Double
            let perpOverlap: Double
            let secondaryDist: Double

            switch direction {
            case .left:
                guard candidate.midX < origin.midX - 1 else { continue }
                primaryDist = origin.minX - candidate.maxX
                perpOverlap = min(origin.maxY, candidate.maxY) - max(origin.minY, candidate.minY)
                secondaryDist = abs(origin.midY - candidate.midY)
            case .right:
                guard candidate.midX > origin.midX + 1 else { continue }
                primaryDist = candidate.minX - origin.maxX
                perpOverlap = min(origin.maxY, candidate.maxY) - max(origin.minY, candidate.minY)
                secondaryDist = abs(origin.midY - candidate.midY)
            case .up:
                guard candidate.midY < origin.midY - 1 else { continue }
                primaryDist = origin.minY - candidate.maxY
                perpOverlap = min(origin.maxX, candidate.maxX) - max(origin.minX, candidate.minX)
                secondaryDist = abs(origin.midX - candidate.midX)
            case .down:
                guard candidate.midY > origin.midY + 1 else { continue }
                primaryDist = candidate.minY - origin.maxY
                perpOverlap = min(origin.maxX, candidate.maxX) - max(origin.minX, candidate.minX)
                secondaryDist = abs(origin.midX - candidate.midX)
            }

            let entry = (idx, max(0, primaryDist), secondaryDist)
            if perpOverlap > 2 {
                alignedCandidates.append(entry)
            } else {
                fallbackCandidates.append(entry)
            }
        }

        let pool = alignedCandidates.isEmpty ? fallbackCandidates : alignedCandidates
        return pool.min { lhs, rhs in
            if abs(lhs.primaryDist - rhs.primaryDist) > 4 {
                return lhs.primaryDist < rhs.primaryDist
            }
            return lhs.secondaryDist < rhs.secondaryDist
        }?.idx
    }

    public static func gridRowCounts(itemCount: Int, bounds: Rect) -> [Int] {
        guard itemCount > 0 else { return [] }
        if itemCount == 1 { return [1] }

        let (cols, rows): (Int, Int) = {
            let isPortrait = bounds.height > bounds.width
            if itemCount == 2 {
                return isPortrait ? (1, 2) : (2, 1)
            }
            let base = Int(ceil(sqrt(Double(itemCount))))
            if isPortrait {
                let r = base
                let c = Int(ceil(Double(itemCount) / Double(r)))
                return (c, r)
            } else {
                let c = base
                let r = Int(ceil(Double(itemCount) / Double(c)))
                return (c, r)
            }
        }()

        var counts: [Int] = []
        var offset = 0
        for rowIndex in 0..<rows {
            let remaining = itemCount - offset
            let take = rowIndex < rows - 1 ? min(cols, remaining) : remaining
            counts.append(take)
            offset += take
        }
        return counts
    }

    private static func centeredRect(in inner: Rect) -> Rect {
        let w = min(inner.width * 0.72, 1100.0).rounded()
        let h = min(inner.height * 0.78, 800.0).rounded()
        let x = (inner.minX + (inner.width - w) * 0.5).rounded()
        let y = (inner.minY + (inner.height - h) * 0.5).rounded()
        return Rect(x: x, y: y, width: w, height: h)
    }

    private static func tryLayoutRects(
        minSizes: [Size],
        inner: Rect,
        mode: LayoutMode,
        formFactor: ScreenFormFactor,
        gap: Double,
        weights: SplitWeights,
        defaultSideRatio: Double,
        enforceMinSize: Bool
    ) -> [Rect]? {
        let resolvedSideRatio = weights.sideMainRatio > 0.1 ? weights.sideMainRatio : defaultSideRatio
        switch mode {
        case .columns:
            return layoutColumns(
                minSizes: minSizes,
                inner: inner,
                gap: gap,
                columnWeights: weights.columnWeights,
                enforceMinSize: enforceMinSize
            )
        case .rows:
            return layoutRows(
                minSizes: minSizes,
                inner: inner,
                gap: gap,
                rowWeights: weights.rowWeights,
                enforceMinSize: enforceMinSize
            )
        case .side:
            return layoutSide(
                minSizes: minSizes,
                inner: inner,
                formFactor: formFactor,
                gap: gap,
                mainRatio: resolvedSideRatio,
                weights: weights,
                enforceMinSize: enforceMinSize
            )
        case .grid:
            return layoutGrid(
                minSizes: minSizes,
                inner: inner,
                formFactor: formFactor,
                gap: gap,
                weights: weights,
                defaultMainRatio: resolvedSideRatio,
                enforceMinSize: enforceMinSize
            )
        case .free:
            return nil
        }
    }

    private static func layoutColumns(
        minSizes: [Size],
        inner: Rect,
        gap: Double,
        columnWeights: [Double],
        enforceMinSize: Bool
    ) -> [Rect]? {
        // Orthogonal full-span height cannot be improved by reducing columns.

        let weights = SplitWeights.normalized(columnWeights, count: minSizes.count)
        let minWidths = minSizes.map { enforceMinSize ? max(0, $0.width) : 0 }
        guard let widths = MinSizeSolver.distributeAxis(
            totalLength: inner.width,
            gap: gap,
            weights: weights,
            minLengths: minWidths
        ) else {
            return nil
        }

        var rects: [Rect] = []
        rects.reserveCapacity(minSizes.count)
        var cursorX = inner.minX.rounded()
        let topY = inner.minY.rounded()
        let height = inner.height.rounded()

        for w in widths {
            rects.append(Rect(x: cursorX, y: topY, width: w, height: height))
            cursorX += w + gap.rounded()
        }
        return rects
    }

    private static func layoutRows(
        minSizes: [Size],
        inner: Rect,
        gap: Double,
        rowWeights: [Double],
        enforceMinSize: Bool
    ) -> [Rect]? {
        // Orthogonal full-span width cannot be improved by reducing rows.

        let weights = SplitWeights.normalized(rowWeights, count: minSizes.count)
        let minHeights = minSizes.map { enforceMinSize ? max(0, $0.height) : 0 }
        guard let heights = MinSizeSolver.distributeAxis(
            totalLength: inner.height,
            gap: gap,
            weights: weights,
            minLengths: minHeights
        ) else {
            return nil
        }

        var rects: [Rect] = []
        rects.reserveCapacity(minSizes.count)
        let leftX = inner.minX.rounded()
        let width = inner.width.rounded()
        var cursorY = inner.minY.rounded()

        for h in heights {
            rects.append(Rect(x: leftX, y: cursorY, width: width, height: h))
            cursorY += h + gap.rounded()
        }
        return rects
    }

    private static func layoutSide(
        minSizes: [Size],
        inner: Rect,
        formFactor: ScreenFormFactor,
        gap: Double,
        mainRatio: Double,
        weights: SplitWeights,
        enforceMinSize: Bool
    ) -> [Rect]? {
        if minSizes.count == 1 {
            let s = minSizes[0]
            if enforceMinSize {
                if s.width > inner.width + 0.5 || s.height > inner.height + 0.5 {
                    return nil
                }
            }
            return [inner.rounded()]
        }

        switch formFactor {
        case .portrait:
            return layoutTopMainBottomGrid(
                minSizes: minSizes,
                inner: inner,
                gap: gap,
                mainRatio: mainRatio,
                columnWeights: weights.columnWeights,
                rowWeights: weights.rowWeights,
                enforceMinSize: enforceMinSize
            )

        case .ultrawide:
            if minSizes.count == 2 {
                return layoutColumns(
                    minSizes: minSizes,
                    inner: inner,
                    gap: gap,
                    columnWeights: weights.columnWeights,
                    enforceMinSize: enforceMinSize
                )
            }
            return layoutDualMainAndRightStack(
                minSizes: minSizes,
                inner: inner,
                gap: gap,
                mainBandRatio: min(0.80, max(0.60, mainRatio + 0.14)),
                mainPairWeights: weights.columnWeights,
                stackWeights: weights.sideStackWeights,
                enforceMinSize: enforceMinSize
            )

        case .standard:
            return layoutLeftMainAndRightStack(
                minSizes: minSizes,
                inner: inner,
                gap: gap,
                mainRatio: mainRatio,
                stackWeights: weights.sideStackWeights,
                enforceMinSize: enforceMinSize
            )
        }
    }

    private static func layoutLeftMainAndRightStack(
        minSizes: [Size],
        inner: Rect,
        gap: Double,
        mainRatio: Double,
        stackWeights: [Double],
        enforceMinSize: Bool
    ) -> [Rect]? {
        let mainMin = minSizes[0]
        let sideMins = Array(minSizes.dropFirst())
        let clampedRatio = min(0.82, max(0.25, mainRatio))

        let sideMinWidth = enforceMinSize ? (sideMins.map { max(0, $0.width) }.max() ?? 0) : 0
        guard let colWidths = MinSizeSolver.distributeAxis(
            totalLength: inner.width,
            gap: gap,
            weights: [clampedRatio, 1.0 - clampedRatio],
            minLengths: [enforceMinSize ? max(0, mainMin.width) : 0, sideMinWidth]
        ) else {
            return nil
        }

        let sideMinHeights = sideMins.map { enforceMinSize ? max(0, $0.height) : 0 }
        let normalizedStackWeights = SplitWeights.normalized(stackWeights, count: sideMins.count)
        guard let sideHeights = MinSizeSolver.distributeAxis(
            totalLength: inner.height,
            gap: gap,
            weights: normalizedStackWeights,
            minLengths: sideMinHeights
        ) else {
            return nil
        }

        let leftX = inner.minX.rounded()
        let topY = inner.minY.rounded()
        let rightX = leftX + colWidths[0] + gap.rounded()

        var rects: [Rect] = [
            Rect(x: leftX, y: topY, width: colWidths[0], height: inner.height.rounded()),
        ]

        var cursorY = topY
        for h in sideHeights {
            rects.append(Rect(x: rightX, y: cursorY, width: colWidths[1], height: h))
            cursorY += h + gap.rounded()
        }
        return rects
    }

    private static func layoutDualMainAndRightStack(
        minSizes: [Size],
        inner: Rect,
        gap: Double,
        mainBandRatio: Double,
        mainPairWeights: [Double],
        stackWeights: [Double],
        enforceMinSize: Bool
    ) -> [Rect]? {
        let mainPair = Array(minSizes.prefix(2))
        let sideMins = Array(minSizes.dropFirst(2))

        let mainPairMinWidth = enforceMinSize
            ? (max(0, mainPair[0].width) + max(0, mainPair[1].width) + gap)
            : 0
        let sideMinWidth = enforceMinSize ? (sideMins.map { max(0, $0.width) }.max() ?? 0) : 0

        guard let bandWidths = MinSizeSolver.distributeAxis(
            totalLength: inner.width,
            gap: gap,
            weights: [mainBandRatio, 1.0 - mainBandRatio],
            minLengths: [mainPairMinWidth, sideMinWidth]
        ) else {
            return nil
        }

        let pairWeights = SplitWeights.normalized(mainPairWeights, count: 2)
        guard let mainWidths = MinSizeSolver.distributeAxis(
            totalLength: bandWidths[0],
            gap: gap,
            weights: pairWeights,
            minLengths: mainPair.map { enforceMinSize ? max(0, $0.width) : 0 }
        ) else {
            return nil
        }

        let sideMinHeights = sideMins.map { enforceMinSize ? max(0, $0.height) : 0 }
        guard let sideHeights = MinSizeSolver.distributeAxis(
            totalLength: inner.height,
            gap: gap,
            weights: SplitWeights.normalized(stackWeights, count: sideMins.count),
            minLengths: sideMinHeights
        ) else {
            return nil
        }

        let leftX = inner.minX.rounded()
        let topY = inner.minY.rounded()
        let main2X = leftX + mainWidths[0] + gap.rounded()
        let sideX = leftX + bandWidths[0] + gap.rounded()
        let fullH = inner.height.rounded()

        var rects: [Rect] = [
            Rect(x: leftX, y: topY, width: mainWidths[0], height: fullH),
            Rect(x: main2X, y: topY, width: mainWidths[1], height: fullH),
        ]

        var cursorY = topY
        for h in sideHeights {
            rects.append(Rect(x: sideX, y: cursorY, width: bandWidths[1], height: h))
            cursorY += h + gap.rounded()
        }
        return rects
    }

    private static func layoutTopMainBottomGrid(
        minSizes: [Size],
        inner: Rect,
        gap: Double,
        mainRatio: Double,
        columnWeights: [Double],
        rowWeights: [Double],
        enforceMinSize: Bool
    ) -> [Rect]? {
        let topMin = minSizes[0]
        let bottomMins = Array(minSizes.dropFirst())
        let clampedRatio = min(0.78, max(0.25, mainRatio))

        let bottomRows: [[Size]] = {
            if bottomMins.count <= 2 {
                return [bottomMins]
            }
            let firstHalf = Int(ceil(Double(bottomMins.count) / 2.0))
            return [
                Array(bottomMins.prefix(firstHalf)),
                Array(bottomMins.dropFirst(firstHalf)),
            ]
        }()

        let bottomMinHeight: Double = {
            guard enforceMinSize else { return 0 }
            let rowSums = bottomRows.map { row in
                row.map { max(0, $0.height) }.max() ?? 0
            }.reduce(0, +)
            return rowSums + max(0, gap) * Double(max(0, bottomRows.count - 1))
        }()

        guard let sectionHeights = MinSizeSolver.distributeAxis(
            totalLength: inner.height,
            gap: gap,
            weights: [clampedRatio, 1.0 - clampedRatio],
            minLengths: [enforceMinSize ? max(0, topMin.height) : 0, bottomMinHeight]
        ) else {
            return nil
        }

        let leftX = inner.minX.rounded()
        let topY = inner.minY.rounded()
        var rects: [Rect] = [
            Rect(x: leftX, y: topY, width: inner.width.rounded(), height: sectionHeights[0]),
        ]

        let bottomStartY = topY + sectionHeights[0] + gap.rounded()
        let bRowMins = bottomRows.map { row in
            enforceMinSize ? (row.map { max(0, $0.height) }.max() ?? 0) : 0
        }
        guard let bRowHeights = MinSizeSolver.distributeAxis(
            totalLength: sectionHeights[1],
            gap: gap,
            weights: SplitWeights.normalized(rowWeights, count: bottomRows.count),
            minLengths: bRowMins
        ) else {
            return nil
        }

        var cursorY = bottomStartY
        for (rowIdx, slice) in bottomRows.enumerated() {
            let rowH = bRowHeights[rowIdx]
            let colMins = slice.map { enforceMinSize ? max(0, $0.width) : 0 }
            guard let colWidths = MinSizeSolver.distributeAxis(
                totalLength: inner.width,
                gap: gap,
                weights: SplitWeights.normalized(columnWeights, count: slice.count),
                minLengths: colMins
            ) else {
                return nil
            }

            var cursorX = leftX
            for w in colWidths {
                rects.append(Rect(x: cursorX, y: cursorY, width: w, height: rowH))
                cursorX += w + gap.rounded()
            }
            cursorY += rowH + gap.rounded()
        }

        return rects
    }

    private static func layoutGrid(
        minSizes: [Size],
        inner: Rect,
        formFactor: ScreenFormFactor,
        gap: Double,
        weights: SplitWeights,
        defaultMainRatio: Double,
        enforceMinSize: Bool
    ) -> [Rect]? {
        if minSizes.count == 1 {
            let s = minSizes[0]
            if enforceMinSize && (s.width > inner.width + 0.5 || s.height > inner.height + 0.5) {
                return nil
            }
            return [inner.rounded()]
        }

        if minSizes.count == 2 {
            if formFactor == .portrait {
                return layoutRows(
                    minSizes: minSizes,
                    inner: inner,
                    gap: gap,
                    rowWeights: weights.rowWeights,
                    enforceMinSize: enforceMinSize
                )
            }
            return layoutColumns(
                minSizes: minSizes,
                inner: inner,
                gap: gap,
                columnWeights: weights.columnWeights,
                enforceMinSize: enforceMinSize
            )
        }

        if minSizes.count == 3 {
            if formFactor == .portrait {
                return layoutTopMainBottomGrid(
                    minSizes: minSizes,
                    inner: inner,
                    gap: gap,
                    mainRatio: defaultMainRatio,
                    columnWeights: weights.columnWeights,
                    rowWeights: weights.rowWeights,
                    enforceMinSize: enforceMinSize
                )
            }
            return layoutLeftMainAndRightStack(
                minSizes: minSizes,
                inner: inner,
                gap: gap,
                mainRatio: defaultMainRatio,
                stackWeights: weights.sideStackWeights,
                enforceMinSize: enforceMinSize
            )
        }

        let rowCounts = gridRowCounts(itemCount: minSizes.count, bounds: inner)
        var rowSlices: [[Size]] = []
        var offset = 0
        for take in rowCounts {
            rowSlices.append(Array(minSizes[offset..<(offset + take)]))
            offset += take
        }

        let rowMinHeights = rowSlices.map { slice in
            enforceMinSize ? (slice.map { max(0, $0.height) }.max() ?? 0) : 0
        }
        let rowWeights = SplitWeights.normalized(weights.rowWeights, count: rowSlices.count)
        guard let rowHeights = MinSizeSolver.distributeAxis(
            totalLength: inner.height,
            gap: gap,
            weights: rowWeights,
            minLengths: rowMinHeights
        ) else {
            return nil
        }

        var rects: [Rect] = []
        rects.reserveCapacity(minSizes.count)
        var cursorY = inner.minY.rounded()

        for (rowIndex, slice) in rowSlices.enumerated() {
            let rowH = rowHeights[rowIndex]
            let colMinWidths = slice.map { enforceMinSize ? max(0, $0.width) : 0 }
            let colWeights = SplitWeights.normalized(weights.columnWeights, count: slice.count)
            guard let colWidths = MinSizeSolver.distributeAxis(
                totalLength: inner.width,
                gap: gap,
                weights: colWeights,
                minLengths: colMinWidths
            ) else {
                return nil
            }

            var cursorX = inner.minX.rounded()
            for w in colWidths {
                rects.append(Rect(x: cursorX, y: cursorY, width: w, height: rowH))
                cursorX += w + gap.rounded()
            }
            cursorY += rowH + gap.rounded()
        }

        return rects
    }

    /// Maps absolute tile frames onto normalized `[0, 1]` coordinates within `bounds` for overview previews.
    public static func normalizedTileRects(tileFrames: [Rect], in bounds: Rect) -> [Rect] {
        guard !tileFrames.isEmpty else { return [] }
        guard bounds.width > 1, bounds.height > 1 else {
            let step = 1.0 / Double(tileFrames.count)
            return tileFrames.indices.map { idx in
                Rect(x: Double(idx) * step, y: 0, width: step, height: 1)
            }
        }

        return tileFrames.map { frame in
            let nx = max(0, min(1, (frame.x - bounds.x) / bounds.width))
            let ny = max(0, min(1, (frame.y - bounds.y) / bounds.height))
            let nw = max(0.05, min(1 - nx, frame.width / bounds.width))
            let nh = max(0.05, min(1 - ny, frame.height / bounds.height))
            return Rect(x: nx, y: ny, width: nw, height: nh)
        }
    }
}
