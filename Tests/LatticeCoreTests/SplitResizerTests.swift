import LatticeCore
import Testing

@Suite("SplitResizer")
struct SplitResizerTests {
    private let innerBounds = Rect(x: 10, y: 35, width: 1000, height: 800)

    @Test("Resizing column right divider updates adjacent column weights")
    func resizeColumnsDivider() {
        let ws = DisplayWorkspace(
            displayID: 1,
            layoutMode: .columns,
            maxTiles: 2,
            tiles: [
                TileSlot(windowIDs: [1]),
                TileSlot(windowIDs: [2]),
            ]
        )
        let tileFrames = [
            Rect(x: 10, y: 35, width: 495, height: 800),
            Rect(x: 515, y: 35, width: 495, height: 800),
        ]
        let draggedNew = Rect(x: 10, y: 35, width: 650, height: 800)

        let updated = SplitResizer.applyResize(
            workspace: ws,
            tileFrames: tileFrames,
            resizedSlotIndex: 0,
            oldFrame: tileFrames[0],
            newFrame: draggedNew,
            innerBounds: innerBounds,
            gap: 10
        )

        let weights = try! #require(updated)
        #expect(weights.columnWeights.count == 2)
        #expect(weights.columnWeights[0] > weights.columnWeights[1])
    }

    @Test("Resizing side main divider clamps sideMainRatio safely")
    func resizeSideMainAndClamps() {
        let ws = DisplayWorkspace(
            displayID: 1,
            layoutMode: .side,
            maxTiles: 3,
            tiles: [
                TileSlot(windowIDs: [1]),
                TileSlot(windowIDs: [2]),
                TileSlot(windowIDs: [3]),
            ],
            splitWeights: SplitWeights(sideMainRatio: 0.58)
        )
        let tileFrames = [
            Rect(x: 10, y: 35, width: 574, height: 800),
            Rect(x: 594, y: 35, width: 416, height: 395),
            Rect(x: 594, y: 440, width: 416, height: 395),
        ]

        // Extreme drag right clamps to <= 0.78
        let extremeNew = Rect(x: 10, y: 35, width: 920, height: 800)
        let updated = SplitResizer.applyResize(
            workspace: ws,
            tileFrames: tileFrames,
            resizedSlotIndex: 0,
            oldFrame: tileFrames[0],
            newFrame: extremeNew,
            innerBounds: innerBounds,
            gap: 10
        )
        let weights = try! #require(updated)
        #expect(weights.sideMainRatio <= 0.78)
        #expect(weights.sideMainRatio >= 0.25)

        // Resizing divider between side stack slots 1 and 2 updates sideStackWeights
        let stackDragged = Rect(x: 594, y: 35, width: 416, height: 500)
        let stackUpdated = SplitResizer.applyResize(
            workspace: ws,
            tileFrames: tileFrames,
            resizedSlotIndex: 1,
            oldFrame: tileFrames[1],
            newFrame: stackDragged,
            innerBounds: innerBounds,
            gap: 10
        )
        let stackWeights = try! #require(stackUpdated)
        #expect(stackWeights.sideStackWeights.count == 2)
        #expect(stackWeights.sideStackWeights[0] > stackWeights.sideStackWeights[1])
    }

    @Test("Resizing outer screen border without internal divider change returns nil")
    func outerEdgeReturnsNil() {
        let ws = DisplayWorkspace(
            displayID: 1,
            layoutMode: .columns,
            maxTiles: 2,
            tiles: [TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2])]
        )
        let tileFrames = [
            Rect(x: 10, y: 35, width: 495, height: 800),
            Rect(x: 515, y: 35, width: 495, height: 800),
        ]
        let outerMoved = Rect(x: 24, y: 35, width: 481, height: 800)

        let updated = SplitResizer.applyResize(
            workspace: ws,
            tileFrames: tileFrames,
            resizedSlotIndex: 0,
            oldFrame: tileFrames[0],
            newFrame: outerMoved,
            innerBounds: innerBounds,
            gap: 10
        )
        #expect(updated == nil)
    }

    @Test("Resizing 3-window grid and ultrawide side dividers updates corresponding weights")
    func resizeThreeWindowGridAndUltrawideSide() {
        // 3-window landscape grid (1 left + 2 stacked right)
        let gridWS = DisplayWorkspace(
            displayID: 1,
            layoutMode: .grid,
            maxTiles: 3,
            tiles: [TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2]), TileSlot(windowIDs: [3])]
        )
        let gridFrames = [
            Rect(x: 10, y: 35, width: 574, height: 800),
            Rect(x: 594, y: 35, width: 416, height: 395),
            Rect(x: 594, y: 440, width: 416, height: 395),
        ]
        let resizedMain = Rect(x: 10, y: 35, width: 680, height: 800)
        let gridWeights = SplitResizer.applyResize(
            workspace: gridWS,
            tileFrames: gridFrames,
            resizedSlotIndex: 0,
            oldFrame: gridFrames[0],
            newFrame: resizedMain,
            innerBounds: innerBounds,
            gap: 10
        )
        #expect(try! #require(gridWeights).sideMainRatio > 0.6)

        // Ultrawide Side (2 main side-by-side + 1 right stack)
        let uwInner = Rect(x: 10, y: 35, width: 3420, height: 1395)
        let uwWS = DisplayWorkspace(
            displayID: 2,
            layoutMode: .side,
            maxTiles: 3,
            tiles: [TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2]), TileSlot(windowIDs: [3])]
        )
        let uwFrames = [
            Rect(x: 10, y: 35, width: 1200, height: 1395),
            Rect(x: 1220, y: 35, width: 1200, height: 1395),
            Rect(x: 2430, y: 35, width: 1000, height: 1395),
        ]
        let widerFirstMain = Rect(x: 10, y: 35, width: 1450, height: 1395)
        let uwWeights = SplitResizer.applyResize(
            workspace: uwWS,
            tileFrames: uwFrames,
            resizedSlotIndex: 0,
            oldFrame: uwFrames[0],
            newFrame: widerFirstMain,
            innerBounds: uwInner,
            gap: 10
        )
        let resolvedUW = try! #require(uwWeights)
        #expect(resolvedUW.columnWeights.count == 2)
        #expect(resolvedUW.columnWeights[0] > resolvedUW.columnWeights[1])
    }

    @Test("Configurable edgeThreshold=1.0 tracks sub-4px divider drags while default ignores jitter")
    func fineEdgeThresholdLiveDrag() {
        let ws = DisplayWorkspace(
            displayID: 1,
            layoutMode: .columns,
            maxTiles: 2,
            tiles: [TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2])]
        )
        let tileFrames = [
            Rect(x: 10, y: 35, width: 495, height: 800),
            Rect(x: 515, y: 35, width: 495, height: 800),
        ]
        let fineDeltaFrame = Rect(x: 10, y: 35, width: 497, height: 800) // +2pt delta

        let defaultResult = SplitResizer.applyResize(
            workspace: ws,
            tileFrames: tileFrames,
            resizedSlotIndex: 0,
            oldFrame: tileFrames[0],
            newFrame: fineDeltaFrame,
            innerBounds: innerBounds,
            gap: 10
        )
        #expect(defaultResult == nil)

        let smoothResult = SplitResizer.applyResize(
            workspace: ws,
            tileFrames: tileFrames,
            resizedSlotIndex: 0,
            oldFrame: tileFrames[0],
            newFrame: fineDeltaFrame,
            innerBounds: innerBounds,
            gap: 10,
            edgeThreshold: 1.0
        )
        let weights = try! #require(smoothResult)
        #expect(weights.columnWeights[0] > weights.columnWeights[1])
    }

    @Test("detectResizedEdges and projectedFrame track left/right/top/bottom drags cleanly")
    func edgeDetectionAndCursorProjection() {
        let anchor = Rect(x: 500, y: 100, width: 600, height: 700)

        let leftExpanded = Rect(x: 440, y: 100, width: 660, height: 700)
        let leftEdges = SplitResizer.detectResizedEdges(oldFrame: anchor, newFrame: leftExpanded)
        #expect(leftEdges == [.left])
        let projLeft = SplitResizer.projectedFrame(anchorFrame: anchor, edges: leftEdges, deltaX: -50, deltaY: 0)
        #expect(projLeft == Rect(x: 450, y: 100, width: 650, height: 700))
        #expect(projLeft.maxX == anchor.maxX)

        let rightExpanded = Rect(x: 500, y: 100, width: 680, height: 700)
        let rightEdges = SplitResizer.detectResizedEdges(oldFrame: anchor, newFrame: rightExpanded)
        #expect(rightEdges == [.right])
        let projRight = SplitResizer.projectedFrame(anchorFrame: anchor, edges: rightEdges, deltaX: 40, deltaY: 0)
        #expect(projRight == Rect(x: 500, y: 100, width: 640, height: 700))

        let topMoved = Rect(x: 500, y: 80, width: 600, height: 720)
        let topEdges = SplitResizer.detectResizedEdges(oldFrame: anchor, newFrame: topMoved)
        #expect(topEdges == [.top])
        let projTop = SplitResizer.projectedFrame(anchorFrame: anchor, edges: topEdges, deltaX: 0, deltaY: 30)
        #expect(projTop == Rect(x: 500, y: 130, width: 600, height: 670))
        #expect(projTop.maxY == anchor.maxY)

        // Clamps below minimum 80px safely
        let clamped = SplitResizer.projectedFrame(anchorFrame: anchor, edges: [.left, .bottom], deltaX: 1000, deltaY: -1000)
        #expect(clamped.width == 80)
        #expect(clamped.maxX == anchor.maxX)
        #expect(clamped.height == 80)
        #expect(clamped.minY == anchor.minY)
    }

    @Test("computeDividers emits accurate internal dividers across all modes and skips free/zoomed/single")
    func computeDividersAllModes() {
        let bounds = Rect(x: 0, y: 25, width: 1600, height: 975)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, respectMinimumSizes: false)

        func makeWindows(_ ids: [WindowID]) -> [WindowID: ManagedWindow] {
            Dictionary(uniqueKeysWithValues: ids.map { id in
                (id, ManagedWindow(id: id, pid: Int32(id), appName: "App\(id)", title: "Win\(id)", frame: .zero, displayID: 1))
            })
        }

        // Single tile, free mode, and zoomed mode emit zero dividers.
        let singleWS = DisplayWorkspace(displayID: 1, layoutMode: .columns, maxTiles: 3, tiles: [TileSlot(windowIDs: [1])])
        let singleRes = LayoutEngine.computeWorkspaceLayout(workspace: singleWS, windowLookup: makeWindows([1]), bounds: bounds, config: config)
        #expect(SplitResizer.computeDividers(workspace: singleWS, tileFrames: singleRes.tileFrames, bounds: bounds, config: config).isEmpty)

        var zoomedWS = DisplayWorkspace(displayID: 1, layoutMode: .columns, maxTiles: 2, tiles: [TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2])])
        zoomedWS.zoomedWindowID = 1
        let zoomedRes = LayoutEngine.computeWorkspaceLayout(workspace: zoomedWS, windowLookup: makeWindows([1, 2]), bounds: bounds, config: config)
        #expect(SplitResizer.computeDividers(workspace: zoomedWS, tileFrames: zoomedRes.tileFrames, bounds: bounds, config: config).isEmpty)

        // 3 columns -> 2 vertical dividers centered in gaps.
        let colWS = DisplayWorkspace(displayID: 1, layoutMode: .columns, maxTiles: 3, tiles: [
            TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2]), TileSlot(windowIDs: [3]),
        ])
        let colRes = LayoutEngine.computeWorkspaceLayout(workspace: colWS, windowLookup: makeWindows([1, 2, 3]), bounds: bounds, config: config)
        let colDivs = SplitResizer.computeDividers(workspace: colWS, tileFrames: colRes.tileFrames, bounds: bounds, config: config)
        #expect(colDivs.count == 2)
        #expect(colDivs.allSatisfy { $0.axis == .vertical })
        #expect(abs(colDivs[0].centerAxisPosition - (colRes.tileFrames[0].maxX + colRes.tileFrames[1].minX) * 0.5) < 0.5)
        #expect(colDivs[0].hitRectAX.width == 12.0)

        // Zero-gap hit rect stays compact (6px) to avoid covering scrollbars.
        let zeroGapConfig = TilingConfig(outerPadding: 0, windowGap: 0, respectMinimumSizes: false)
        let zeroRes = LayoutEngine.computeWorkspaceLayout(workspace: colWS, windowLookup: makeWindows([1, 2, 3]), bounds: bounds, config: zeroGapConfig)
        let zeroDivs = SplitResizer.computeDividers(workspace: colWS, tileFrames: zeroRes.tileFrames, bounds: bounds, config: zeroGapConfig)
        #expect(zeroDivs.count == 2)
        #expect(zeroDivs[0].hitRectAX.width == 6.0)

        // 2x2 Grid -> 1 horizontal + 1 vertical divider.
        let gridWS = DisplayWorkspace(displayID: 1, layoutMode: .grid, maxTiles: 4, tiles: [
            TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2]), TileSlot(windowIDs: [3]), TileSlot(windowIDs: [4]),
        ])
        let gridRes = LayoutEngine.computeWorkspaceLayout(workspace: gridWS, windowLookup: makeWindows([1, 2, 3, 4]), bounds: bounds, config: config)
        let gridDivs = SplitResizer.computeDividers(workspace: gridWS, tileFrames: gridRes.tileFrames, bounds: bounds, config: config)
        #expect(gridDivs.count == 2)
        #expect(gridDivs.filter { $0.axis == .horizontal }.count == 1)
        #expect(gridDivs.filter { $0.axis == .vertical }.count == 1)

        // Standard Side with 3 tiles -> 1 vertical main divider + 1 horizontal right-stack divider.
        let sideWS = DisplayWorkspace(displayID: 1, layoutMode: .side, maxTiles: 3, tiles: [
            TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2]), TileSlot(windowIDs: [3]),
        ])
        let sideRes = LayoutEngine.computeWorkspaceLayout(workspace: sideWS, windowLookup: makeWindows([1, 2, 3]), bounds: bounds, config: config)
        let sideDivs = SplitResizer.computeDividers(workspace: sideWS, tileFrames: sideRes.tileFrames, bounds: bounds, config: config)
        #expect(sideDivs.count == 2)
        #expect(sideDivs.contains { $0.kind == .sideMainVertical && $0.leadingSlotIndices == [0] && $0.trailingSlotIndices == [1, 2] })
        #expect(sideDivs.contains { $0.axis == .horizontal && $0.leadingSlotIndices == [1] && $0.trailingSlotIndices == [2] })

        // Ultrawide Side with 4 tiles -> 2 vertical dividers (pair + band) + 1 horizontal stack divider.
        let uwBounds = Rect(x: 0, y: 25, width: 3440, height: 1415)
        let uwWS = DisplayWorkspace(displayID: 1, layoutMode: .side, maxTiles: 4, tiles: [
            TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2]), TileSlot(windowIDs: [3]), TileSlot(windowIDs: [4]),
        ])
        let uwRes = LayoutEngine.computeWorkspaceLayout(workspace: uwWS, windowLookup: makeWindows([1, 2, 3, 4]), bounds: uwBounds, config: config)
        let uwDivs = SplitResizer.computeDividers(workspace: uwWS, tileFrames: uwRes.tileFrames, bounds: uwBounds, config: config)
        #expect(uwDivs.count == 3)
        #expect(uwDivs.contains { $0.kind == .dualMainBand && $0.leadingSlotIndices == [0, 1] && $0.trailingSlotIndices == [2, 3] })

        // Portrait Side with 3 tiles -> 1 horizontal main divider + 1 vertical bottom divider.
        let portraitBounds = Rect(x: 0, y: 25, width: 1080, height: 1895)
        let pRes = LayoutEngine.computeWorkspaceLayout(workspace: sideWS, windowLookup: makeWindows([1, 2, 3]), bounds: portraitBounds, config: config)
        let pDivs = SplitResizer.computeDividers(workspace: sideWS, tileFrames: pRes.tileFrames, bounds: portraitBounds, config: config)
        #expect(pDivs.count == 2)
        #expect(pDivs.contains { $0.kind == .sideMainHorizontal && $0.leadingSlotIndices == [0] && $0.trailingSlotIndices == [1, 2] })
        #expect(pDivs.contains { $0.axis == .vertical && $0.leadingSlotIndices == [1] && $0.trailingSlotIndices == [2] })
    }

    @Test("applyDividerDrag tracks cursor position accurately and clamps cleanly at extremes")
    func applyDividerDragTracksCursorAndClamps() {
        let bounds = Rect(x: 0, y: 25, width: 1600, height: 975)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, respectMinimumSizes: false)
        let inner = bounds.insetBy(dx: 10, dy: 10)
        let windows = Dictionary(uniqueKeysWithValues: (1...3).map { id in
            (WindowID(id), ManagedWindow(id: WindowID(id), pid: Int32(id), appName: "A", title: "T", frame: .zero, displayID: 1))
        })

        // Dragging 3-column divider 0 to x = 620 positions gap center right at 620 without disturbing col 2.
        let ws = DisplayWorkspace(displayID: 1, layoutMode: .columns, maxTiles: 3, tiles: [
            TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2]), TileSlot(windowIDs: [3]),
        ])
        let initialRes = LayoutEngine.computeWorkspaceLayout(workspace: ws, windowLookup: windows, bounds: bounds, config: config)
        let divs = SplitResizer.computeDividers(workspace: ws, tileFrames: initialRes.tileFrames, bounds: bounds, config: config)
        let div0 = try! #require(divs.first)

        let targetX = 620.0
        let updatedWeights = try! #require(SplitResizer.applyDividerDrag(
            divider: div0,
            workspace: ws,
            initialTileFrames: initialRes.tileFrames,
            axisPosition: targetX,
            innerBounds: inner,
            gap: config.windowGap
        ))
        var draggedWS = ws
        draggedWS.splitWeights = updatedWeights
        let draggedRes = LayoutEngine.computeWorkspaceLayout(workspace: draggedWS, windowLookup: windows, bounds: bounds, config: config)
        let actualGapCenter = (draggedRes.tileFrames[0].maxX + draggedRes.tileFrames[1].minX) * 0.5
        #expect(abs(actualGapCenter - targetX) <= 1.5)
        #expect(abs(draggedRes.tileFrames[2].width - initialRes.tileFrames[2].width) <= 1.0)

        // Dragging past extreme left clamps cleanly without collapsing slot 0.
        let extremeWeights = try! #require(SplitResizer.applyDividerDrag(
            divider: div0,
            workspace: ws,
            initialTileFrames: initialRes.tileFrames,
            axisPosition: -500.0,
            innerBounds: inner,
            gap: config.windowGap
        ))
        var extremeWS = ws
        extremeWS.splitWeights = extremeWeights
        let extremeRes = LayoutEngine.computeWorkspaceLayout(workspace: extremeWS, windowLookup: windows, bounds: bounds, config: config)
        #expect(extremeRes.tileFrames[0].width >= 140.0)
    }

    @Test("computeBackgroundTuckSpecs guarantees tucked background windows stay strictly inside tiles across full drag range")
    func backgroundTuckSpecsStayStrictlyCovered() {
        let bounds = Rect(x: 0, y: 25, width: 1600, height: 975)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, respectMinimumSizes: false)
        let inner = bounds.insetBy(dx: 10, dy: 10)

        // 3 columns: Slot 0 has [10 (active), 11 (bg)], Slot 1 has [20 (active), 21 (bg)], Slot 2 has [30 (active), 31 (bg)].
        let ws = DisplayWorkspace(displayID: 1, layoutMode: .columns, maxTiles: 3, tiles: [
            TileSlot(windowIDs: [10, 11], activeWindowID: 10),
            TileSlot(windowIDs: [20, 21], activeWindowID: 20),
            TileSlot(windowIDs: [30, 31], activeWindowID: 30),
        ])
        let allIDs: [WindowID] = [10, 11, 20, 21, 30, 31]
        let windows = Dictionary(uniqueKeysWithValues: allIDs.map { id in
            (id, ManagedWindow(id: id, pid: Int32(id), appName: "App", title: "W\(id)", frame: .zero, displayID: 1))
        })

        let initialRes = LayoutEngine.computeWorkspaceLayout(workspace: ws, windowLookup: windows, bounds: bounds, config: config)
        let divs = SplitResizer.computeDividers(workspace: ws, tileFrames: initialRes.tileFrames, bounds: bounds, config: config)
        let div0 = try! #require(divs.first) // Between Slot 0 and Slot 1

        let specs = SplitResizer.computeBackgroundTuckSpecs(
            divider: div0,
            workspace: ws,
            initialTileFrames: initialRes.tileFrames,
            windowLookup: windows,
            bounds: bounds,
            config: config
        )

        // Only background windows 11 (Slot 0) and 21 (Slot 1) should be tucked — NEVER active windows or untouched Slot 2 (31).
        #expect(Set(specs.map(\.windowID)) == Set([11, 21]))

        let spec11 = try! #require(specs.first { $0.windowID == 11 })
        let spec21 = try! #require(specs.first { $0.windowID == 21 })
        #expect(spec11.anchorRight == false)
        #expect(spec11.anchorBottom == false)
        #expect(spec21.anchorRight == true)
        #expect(spec21.anchorBottom == false)

        // Sweep drag across the ENTIRE screen width and verify tucked rects stay 100% contained inside live tile frames!
        for step in 0...10 {
            let dragX = inner.minX + inner.width * (Double(step) / 10.0)
            let w = try! #require(SplitResizer.applyDividerDrag(
                divider: div0,
                workspace: ws,
                initialTileFrames: initialRes.tileFrames,
                axisPosition: dragX,
                innerBounds: inner,
                gap: config.windowGap
            ))
            var sweepWS = ws
            sweepWS.splitWeights = w
            let sweepRes = LayoutEngine.computeWorkspaceLayout(workspace: sweepWS, windowLookup: windows, bounds: bounds, config: config)

            let tucked11 = Rect(origin: spec11.safeOrigin, size: spec11.targetSize)
            let tucked21 = Rect(
                origin: Point(x: spec21.slotBounds.maxX - spec21.targetSize.width, y: spec21.safeOrigin.y),
                size: spec21.targetSize
            )
            #expect(sweepRes.tileFrames[0].contains(tucked11, tolerance: 1.5))
            #expect(sweepRes.tileFrames[1].contains(tucked21, tolerance: 1.5))
        }
    }

    @Test("computeBackgroundTuckSpecsForEdgeResize merges corner drags and respects excludingWindowIDs")
    func edgeResizeTuckSpecsCornerDrag() {
        let bounds = Rect(x: 0, y: 25, width: 1600, height: 975)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, respectMinimumSizes: false)

        // 2x2 grid where Slot 0 has active 1 + bg 11, Slot 1 has active 2 + bg 12, Slot 2 has active 3 + bg 13, Slot 3 has active 4.
        let ws = DisplayWorkspace(displayID: 1, layoutMode: .grid, maxTiles: 4, tiles: [
            TileSlot(windowIDs: [1, 11], activeWindowID: 1),
            TileSlot(windowIDs: [2, 12], activeWindowID: 2),
            TileSlot(windowIDs: [3, 13], activeWindowID: 3),
            TileSlot(windowIDs: [4], activeWindowID: 4),
        ])
        let allIDs: [WindowID] = [1, 11, 2, 12, 3, 13, 4]
        let windows = Dictionary(uniqueKeysWithValues: allIDs.map { id in
            (id, ManagedWindow(id: id, pid: Int32(id), appName: "App", title: "W\(id)", frame: .zero, displayID: 1))
        })

        let initialRes = LayoutEngine.computeWorkspaceLayout(workspace: ws, windowLookup: windows, bounds: bounds, config: config)
        let specs = SplitResizer.computeBackgroundTuckSpecsForEdgeResize(
            workspace: ws,
            initialTileFrames: initialRes.tileFrames,
            resizedSlotIndex: 0,
            edges: [.right, .bottom],
            windowLookup: windows,
            bounds: bounds,
            config: config,
            excludingWindowIDs: [1]
        )

        #expect(Set(specs.map(\.windowID)) == Set([11, 12, 13]))
        let spec11 = try! #require(specs.first { $0.windowID == 11 })
        let spec12 = try! #require(specs.first { $0.windowID == 12 })
        let spec13 = try! #require(specs.first { $0.windowID == 13 })

        // Slot 0 shrinks on BOTH axes (top-left anchored).
        #expect(spec11.targetSize.width < initialRes.tileFrames[0].width)
        #expect(spec11.targetSize.height < initialRes.tileFrames[0].height)
        #expect(spec11.anchorRight == false && spec11.anchorBottom == false)

        // Slot 1 (top-right) anchors right; Slot 2 (bottom-left) anchors bottom.
        #expect(spec12.anchorRight == true)
        #expect(spec13.anchorBottom == true)
    }

    @Test("computeBackgroundTuckSpecs handles laptop 4-tile Side (<100px safeRect), already-parked slots, indirect MinSizeSolver slots, and disjoint ultrawide translating slots")
    func backgroundTuckEdgeCases() {
        // 1) 14" MacBook Pro Side layout with 4 tiles (1 left + 3 stacked right):
        // pair height is ~562px so 15% min is ~84px (< 100px) — MUST still tuck!
        let mbpBounds = Rect(x: 0, y: 37, width: 1512, height: 885)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, respectMinimumSizes: false)
        let side4WS = DisplayWorkspace(displayID: 1, layoutMode: .side, maxTiles: 4, tiles: [
            TileSlot(windowIDs: [1]),
            TileSlot(windowIDs: [2, 22], activeWindowID: 2),
            TileSlot(windowIDs: [3, 33], activeWindowID: 3),
            TileSlot(windowIDs: [4]),
        ])
        let side4Windows = Dictionary(uniqueKeysWithValues: [1, 2, 22, 3, 33, 4].map { id in
            (WindowID(id), ManagedWindow(id: WindowID(id), pid: Int32(id), appName: "A", title: "W\(id)", frame: .zero, displayID: 1))
        })
        let side4Res = LayoutEngine.computeWorkspaceLayout(workspace: side4WS, windowLookup: side4Windows, bounds: mbpBounds, config: config)
        let side4Divs = SplitResizer.computeDividers(workspace: side4WS, tileFrames: side4Res.tileFrames, bounds: mbpBounds, config: config)
        let stackDiv01 = try! #require(side4Divs.first { $0.axis == .horizontal && $0.leadingSlotIndices == [1] })
        let side4Specs = SplitResizer.computeBackgroundTuckSpecs(
            divider: stackDiv01,
            workspace: side4WS,
            initialTileFrames: side4Res.tileFrames,
            windowLookup: side4Windows,
            bounds: mbpBounds,
            config: config
        )
        #expect(Set(side4Specs.map(\.windowID)) == Set([22, 33]))
        #expect(side4Specs.allSatisfy { !$0.requiresDynamicPositioning && $0.targetSize.height >= 20.0 && $0.targetSize.height < 100.0 })

        // 2) Slot 0 already starts at its minimum bound (15%): MUST still be returned with alreadyParked == true
        // so it receives 0 live drag IPCs while expanding outward and restores cleanly on mouseUp.
        let parkedWS = DisplayWorkspace(
            displayID: 1,
            layoutMode: .columns,
            maxTiles: 2,
            tiles: [
                TileSlot(windowIDs: [10, 11], activeWindowID: 10),
                TileSlot(windowIDs: [20, 21], activeWindowID: 20),
            ],
            splitWeights: SplitWeights(columnWeights: [0.15, 0.85])
        )
        let parkedWindows = Dictionary(uniqueKeysWithValues: [10, 11, 20, 21].map { id in
            (WindowID(id), ManagedWindow(id: WindowID(id), pid: Int32(id), appName: "A", title: "W\(id)", frame: .zero, displayID: 1))
        })
        let parkedRes = LayoutEngine.computeWorkspaceLayout(workspace: parkedWS, windowLookup: parkedWindows, bounds: mbpBounds, config: config)
        let parkedDiv = try! #require(SplitResizer.computeDividers(workspace: parkedWS, tileFrames: parkedRes.tileFrames, bounds: mbpBounds, config: config).first)
        let parkedSpecs = SplitResizer.computeBackgroundTuckSpecs(
            divider: parkedDiv,
            workspace: parkedWS,
            initialTileFrames: parkedRes.tileFrames,
            windowLookup: parkedWindows,
            bounds: mbpBounds,
            config: config
        )
        let spec11 = try! #require(parkedSpecs.first { $0.windowID == 11 })
        let spec21 = try! #require(parkedSpecs.first { $0.windowID == 21 })
        #expect(spec11.alreadyParked == true)
        #expect(spec21.alreadyParked == false)

        // 3) 3 columns with respectMinimumSizes == true where Slot 0 locks at minWidth=400, causing Slot 2
        // (indirectly redistributed by MinSizeSolver) to also resize/shift -> Slot 2 background MUST be tucked too!
        let minConfig = TilingConfig(outerPadding: 10, windowGap: 10, respectMinimumSizes: true)
        let col3WS = DisplayWorkspace(displayID: 1, layoutMode: .columns, maxTiles: 3, tiles: [
            TileSlot(windowIDs: [10, 11], activeWindowID: 10),
            TileSlot(windowIDs: [20], activeWindowID: 20),
            TileSlot(windowIDs: [30, 31], activeWindowID: 30),
        ])
        let col3Windows: [WindowID: ManagedWindow] = [
            10: ManagedWindow(id: 10, pid: 10, appName: "A", title: "10", frame: .zero, displayID: 1, knownMinSize: Size(width: 400, height: 200)),
            11: ManagedWindow(id: 11, pid: 11, appName: "A", title: "11", frame: .zero, displayID: 1),
            20: ManagedWindow(id: 20, pid: 20, appName: "A", title: "20", frame: .zero, displayID: 1, knownMinSize: Size(width: 400, height: 200)),
            30: ManagedWindow(id: 30, pid: 30, appName: "A", title: "30", frame: .zero, displayID: 1),
            31: ManagedWindow(id: 31, pid: 31, appName: "A", title: "31", frame: .zero, displayID: 1),
        ]
        let col3Res = LayoutEngine.computeWorkspaceLayout(workspace: col3WS, windowLookup: col3Windows, bounds: mbpBounds, config: minConfig)
        let col3Div0 = try! #require(SplitResizer.computeDividers(workspace: col3WS, tileFrames: col3Res.tileFrames, bounds: mbpBounds, config: minConfig).first)
        let col3Specs = SplitResizer.computeBackgroundTuckSpecs(
            divider: col3Div0,
            workspace: col3WS,
            initialTileFrames: col3Res.tileFrames,
            windowLookup: col3Windows,
            bounds: mbpBounds,
            config: minConfig
        )
        #expect(Set(col3Specs.map(\.windowID)).contains(31))

        // 4) Ultrawide Side layout with skewed columnWeights [0.85, 0.15] dragging .dualMainBand:
        // Slot 1 translates horizontally so rMin ∩ rMax is disjoint -> emits requiresDynamicPositioning == true
        // and clampedTuckOrigin keeps it strictly inside every swept live frame via position-only shifts!
        let uwBounds = Rect(x: 0, y: 25, width: 3440, height: 1415)
        let uwInner = uwBounds.insetBy(dx: 10, dy: 10)
        let uwWS = DisplayWorkspace(
            displayID: 1,
            layoutMode: .side,
            maxTiles: 3,
            tiles: [
                TileSlot(windowIDs: [1]),
                TileSlot(windowIDs: [2, 22], activeWindowID: 2),
                TileSlot(windowIDs: [3]),
            ],
            splitWeights: SplitWeights(columnWeights: [0.85, 0.15], sideMainRatio: 0.50)
        )
        let uwWindows = Dictionary(uniqueKeysWithValues: [1, 2, 22, 3].map { id in
            (WindowID(id), ManagedWindow(id: WindowID(id), pid: Int32(id), appName: "A", title: "W\(id)", frame: .zero, displayID: 1))
        })
        let uwRes = LayoutEngine.computeWorkspaceLayout(workspace: uwWS, windowLookup: uwWindows, bounds: uwBounds, config: config)
        let uwDivs = SplitResizer.computeDividers(workspace: uwWS, tileFrames: uwRes.tileFrames, bounds: uwBounds, config: config)
        let bandDiv = try! #require(uwDivs.first { $0.kind == .dualMainBand })
        let uwSpecs = SplitResizer.computeBackgroundTuckSpecs(
            divider: bandDiv,
            workspace: uwWS,
            initialTileFrames: uwRes.tileFrames,
            windowLookup: uwWindows,
            bounds: uwBounds,
            config: config
        )
        let spec22 = try! #require(uwSpecs.first { $0.windowID == 22 })
        #expect(spec22.requiresDynamicPositioning == true)

        var currentOrigin = spec22.safeOrigin
        for step in 0...10 {
            let dragX = uwInner.minX + uwInner.width * (Double(step) / 10.0)
            let w = try! #require(SplitResizer.applyDividerDrag(
                divider: bandDiv,
                workspace: uwWS,
                initialTileFrames: uwRes.tileFrames,
                axisPosition: dragX,
                innerBounds: uwInner,
                gap: config.windowGap
            ))
            var sweepWS = uwWS
            sweepWS.splitWeights = w
            let sweepRes = LayoutEngine.computeWorkspaceLayout(workspace: sweepWS, windowLookup: uwWindows, bounds: uwBounds, config: config)
            if let next = SplitResizer.clampedTuckOrigin(
                currentOrigin: currentOrigin,
                tuckedSize: spec22.targetSize,
                within: sweepRes.tileFrames[1]
            ) {
                currentOrigin = next
            }
            let tuckedRect = Rect(origin: currentOrigin, size: spec22.targetSize)
            #expect(sweepRes.tileFrames[1].contains(tuckedRect, tolerance: 1.5))
        }
    }
}
