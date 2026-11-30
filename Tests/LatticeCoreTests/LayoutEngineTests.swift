import LatticeCore
import Testing

@Suite("LayoutEngine")
struct LayoutEngineTests {
    private let landscapeBounds = Rect(x: 0, y: 25, width: 1440, height: 875)
    private let ultrawideBounds = Rect(x: 0, y: 25, width: 3440, height: 1415)
    private let portraitBounds = Rect(x: 0, y: 25, width: 900, height: 1400)

    private func makeWindows(count: Int, minSize: Size? = nil) -> [ManagedWindow] {
        (1...count).map { index in
            ManagedWindow(
                id: WindowID(index),
                pid: Int32(100 + index),
                bundleID: "com.example.app\(index)",
                appName: "App \(index)",
                title: "Window \(index)",
                frame: Rect(x: 0, y: 0, width: 500, height: 400),
                displayID: 1,
                knownMinSize: minSize
            )
        }
    }

    private func assertNonOverlappingAndContained(
        _ frames: [WindowID: Rect],
        within bounds: Rect,
        padding: Double
    ) {
        let inner = bounds.insetBy(dx: padding, dy: padding)
        let rectList = Array(frames.values)
        for rect in rectList {
            #expect(rect.width > 0)
            #expect(rect.height > 0)
            #expect(inner.contains(rect, tolerance: 1.0))
        }
        for i in 0..<rectList.count {
            for j in (i + 1)..<rectList.count {
                #expect(!rectList[i].intersects(rectList[j]))
            }
        }
    }

    @Test("Grid layout handles 1 to 6 windows in landscape with 1-left + 2-right for 3 windows")
    func gridLandscape() {
        let config = TilingConfig(outerPadding: 10, windowGap: 10)
        for count in 1...6 {
            let windows = makeWindows(count: count)
            let result = LayoutEngine.computeLayout(
                windows: windows,
                bounds: landscapeBounds,
                mode: .grid,
                config: config
            )
            #expect(result.overflowWindowIDs.isEmpty)
            #expect(result.frames.count == count)
            assertNonOverlappingAndContained(result.frames, within: landscapeBounds, padding: 10)
        }

        // For 3 windows in landscape: slot 1 takes full height on left, slots 2 & 3 stack on right.
        let three = LayoutEngine.computeLayout(
            windows: makeWindows(count: 3),
            bounds: landscapeBounds,
            mode: .grid,
            config: config
        )
        let f1 = try! #require(three.frames[1])
        let f2 = try! #require(three.frames[2])
        let f3 = try! #require(three.frames[3])
        #expect(f1.height == 855)
        #expect(f1.width > f2.width)
        #expect(f2.minX == f3.minX)
        #expect(f3.minY > f2.maxY)
    }

    @Test("Grid layout adapts 2 and 3 windows on portrait screens")
    func gridPortrait() {
        let config = TilingConfig(outerPadding: 10, windowGap: 10)
        let two = LayoutEngine.computeLayout(
            windows: makeWindows(count: 2),
            bounds: portraitBounds,
            mode: .grid,
            config: config
        )
        let p1 = try! #require(two.frames[1])
        let p2 = try! #require(two.frames[2])
        #expect(p1.minX == p2.minX)
        #expect(p2.minY > p1.maxY)
        assertNonOverlappingAndContained(two.frames, within: portraitBounds, padding: 10)

        // 3 windows in portrait: 1 big on top + 2 side-by-side below
        let three = LayoutEngine.computeLayout(
            windows: makeWindows(count: 3),
            bounds: portraitBounds,
            mode: .grid,
            config: config
        )
        let t1 = try! #require(three.frames[1])
        let t2 = try! #require(three.frames[2])
        let t3 = try! #require(three.frames[3])
        #expect(t1.width == 880)
        #expect(t2.minY == t3.minY)
        #expect(t2.maxX < t3.minX)
        assertNonOverlappingAndContained(three.frames, within: portraitBounds, padding: 10)
    }

    @Test("Columns and Rows layouts partition axis cleanly and fold columns on portrait")
    func columnsAndRows() {
        let config = TilingConfig(outerPadding: 12, windowGap: 8)
        let windows = makeWindows(count: 3)

        let colResult = LayoutEngine.computeLayout(
            windows: windows,
            bounds: landscapeBounds,
            mode: .columns,
            config: config
        )
        assertNonOverlappingAndContained(colResult.frames, within: landscapeBounds, padding: 12)
        #expect(colResult.frames[1]!.maxX < colResult.frames[2]!.minX)
        #expect(colResult.frames[2]!.maxX < colResult.frames[3]!.minX)

        let rowResult = LayoutEngine.computeLayout(
            windows: windows,
            bounds: landscapeBounds,
            mode: .rows,
            config: config
        )
        assertNonOverlappingAndContained(rowResult.frames, within: landscapeBounds, padding: 12)
        #expect(rowResult.frames[1]!.maxY < rowResult.frames[2]!.minY)
        #expect(rowResult.frames[2]!.maxY < rowResult.frames[3]!.minY)

        // Portrait columns fold to rows
        let portraitCols = LayoutEngine.computeLayout(
            windows: windows,
            bounds: portraitBounds,
            mode: .columns,
            config: config
        )
        #expect(portraitCols.frames[1]!.minX == portraitCols.frames[2]!.minX)
        #expect(portraitCols.frames[1]!.maxY < portraitCols.frames[2]!.minY)
    }

    @Test("Side layout adapts to standard, ultrawide (dual-main + stack), and portrait screens")
    func sideLayoutFormFactors() {
        let config = TilingConfig(outerPadding: 10, windowGap: 10, sideMainRatio: 0.6)

        // Standard: 1 left main + 3 stacked right
        let stdResult = LayoutEngine.computeLayout(
            windows: makeWindows(count: 4),
            bounds: landscapeBounds,
            mode: .side,
            config: config
        )
        assertNonOverlappingAndContained(stdResult.frames, within: landscapeBounds, padding: 10)
        #expect(stdResult.frames[1]!.width > stdResult.frames[2]!.width)
        #expect(stdResult.frames[1]!.height == 855)
        #expect(stdResult.frames[2]!.minX == stdResult.frames[3]!.minX)

        // Ultrawide: 2 big main side-by-side + 3 stacked in right column (5 windows total)
        let uwResult = LayoutEngine.computeLayout(
            windows: makeWindows(count: 5),
            bounds: ultrawideBounds,
            mode: .side,
            config: config
        )
        assertNonOverlappingAndContained(uwResult.frames, within: ultrawideBounds, padding: 10)
        let m1 = try! #require(uwResult.frames[1])
        let m2 = try! #require(uwResult.frames[2])
        let s1 = try! #require(uwResult.frames[3])
        let s2 = try! #require(uwResult.frames[4])
        let s3 = try! #require(uwResult.frames[5])
        #expect(m1.height == 1395)
        #expect(m2.height == 1395)
        #expect(m1.maxX < m2.minX)
        #expect(m2.maxX < s1.minX)
        #expect(s1.minX == s2.minX && s2.minX == s3.minX)
        #expect(s1.maxY < s2.minY && s2.maxY < s3.minY)

        // Portrait Side: top main + bottom 2x2 grid for 5 windows
        let portResult = LayoutEngine.computeLayout(
            windows: makeWindows(count: 5),
            bounds: portraitBounds,
            mode: .side,
            config: config
        )
        assertNonOverlappingAndContained(portResult.frames, within: portraitBounds, padding: 10)
        #expect(portResult.frames[1]!.width == 880)
        #expect(portResult.frames[2]!.minY > portResult.frames[1]!.maxY)
        #expect(portResult.frames[2]!.maxX < portResult.frames[3]!.minX)
    }

    @Test("Screen form factor, supportedTileRange, and previewRects behave cleanly")
    func formFactorsRangesAndPreviews() {
        #expect(LayoutEngine.screenFormFactor(for: landscapeBounds) == .standard)
        #expect(LayoutEngine.screenFormFactor(for: ultrawideBounds) == .ultrawide)
        #expect(LayoutEngine.screenFormFactor(for: portraitBounds) == .portrait)

        #expect(LayoutEngine.supportedTileRange(for: .side, bounds: ultrawideBounds) == 1...5)
        #expect(LayoutEngine.supportedTileRange(for: .grid, bounds: portraitBounds) == 1...3)
        #expect(LayoutEngine.supportedTileRange(for: .columns, bounds: landscapeBounds) == 1...3)

        for mode in LayoutMode.tilingCases {
            let rects = LayoutEngine.previewRects(mode: mode, tileCount: 4, bounds: ultrawideBounds)
            #expect(rects.count == 4)
            for rect in rects {
                #expect(rect.minX >= 0 && rect.maxX <= 1.001)
                #expect(rect.minY >= 0 && rect.maxY <= 1.001)
                #expect(rect.width > 0 && rect.height > 0)
            }
        }
        #expect(LayoutEngine.previewRects(mode: .free, tileCount: 1, bounds: ultrawideBounds).count == 2)
    }

    @Test("Workspace layout emits stackBadges and handles zoom")
    func workspaceLayoutStackAndZoom() {
        let windows = makeWindows(count: 4)
        let lookup = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        let config = TilingConfig(outerPadding: 10, windowGap: 10, defaultMaxTiles: 2)

        var ws = DisplayWorkspace(
            displayID: 1,
            layoutMode: .columns,
            maxTiles: 2,
            tiles: [
                TileSlot(windowIDs: [1], activeWindowID: 1),
                TileSlot(windowIDs: [2, 3], activeWindowID: 3),
            ],
            floatingOverflowIDs: [4]
        )

        let portraitResult = LayoutEngine.computeWorkspaceLayout(
            workspace: ws,
            windowLookup: lookup,
            bounds: portraitBounds,
            config: config
        )

        #expect(portraitResult.tileFrames.count == 2)
        #expect(portraitResult.tileFrames[0].minX == portraitResult.tileFrames[1].minX)
        #expect(portraitResult.tileFrames[1].minY > portraitResult.tileFrames[0].maxY)
        #expect(portraitResult.frames[2] == portraitResult.frames[3])
        #expect(portraitResult.stackBadges[3]?.totalCount == 2)
        #expect(portraitResult.stackBadges[3]?.activeIndex == 1)
        #expect(portraitResult.centeredFloatWindowIDs == [4])

        ws.zoomedWindowID = 1
        let zoomedResult = LayoutEngine.computeWorkspaceLayout(
            workspace: ws,
            windowLookup: lookup,
            bounds: landscapeBounds,
            config: config
        )
        #expect(zoomedResult.frames[1] == landscapeBounds.insetBy(dx: 10, dy: 10).rounded())
    }

    @Test("Neighbor navigation resolves left/right/up/down tiles accurately")
    func neighborNavigation() {
        let tileFrames = [
            Rect(x: 10, y: 10, width: 400, height: 400),
            Rect(x: 420, y: 10, width: 400, height: 400),
            Rect(x: 10, y: 420, width: 400, height: 400),
            Rect(x: 420, y: 420, width: 400, height: 400),
        ]

        #expect(LayoutEngine.neighborTileIndex(from: 0, direction: .right, tileFrames: tileFrames) == 1)
        #expect(LayoutEngine.neighborTileIndex(from: 0, direction: .down, tileFrames: tileFrames) == 2)
        #expect(LayoutEngine.neighborTileIndex(from: 3, direction: .left, tileFrames: tileFrames) == 2)
        #expect(LayoutEngine.neighborTileIndex(from: 3, direction: .up, tileFrames: tileFrames) == 1)
        #expect(LayoutEngine.neighborTileIndex(from: 0, direction: .left, tileFrames: tileFrames) == nil)
    }

    @Test("Free mode returns empty LayoutResult and SplitResizer returns nil")
    func freeModeDoesNotTile() {
        let windows = makeWindows(count: 3)
        let lookup = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        let config = TilingConfig()

        let flatResult = LayoutEngine.computeLayout(
            windows: windows,
            bounds: landscapeBounds,
            mode: .free,
            config: config
        )
        #expect(flatResult.frames.isEmpty)
        #expect(flatResult.tileFrames.isEmpty)

        let ws = DisplayWorkspace(
            displayID: 1,
            layoutMode: .free,
            maxTiles: 3,
            tiles: [TileSlot(windowIDs: [1]), TileSlot(windowIDs: [2])]
        )
        let wsResult = LayoutEngine.computeWorkspaceLayout(
            workspace: ws,
            windowLookup: lookup,
            bounds: landscapeBounds,
            config: config
        )
        #expect(wsResult.frames.isEmpty)
        #expect(LayoutEngine.supportedTileRange(for: .free, bounds: landscapeBounds) == 1...1)

        let split = SplitResizer.applyResize(
            workspace: ws,
            tileFrames: [Rect(x: 10, y: 10, width: 500, height: 500), Rect(x: 520, y: 10, width: 500, height: 500)],
            resizedSlotIndex: 0,
            oldFrame: Rect(x: 10, y: 10, width: 500, height: 500),
            newFrame: Rect(x: 10, y: 10, width: 600, height: 500),
            innerBounds: landscapeBounds,
            gap: 10
        )
        #expect(split == nil)
    }

    @Test("normalizedTileRects maps tile frames cleanly into [0, 1] overview bounds")
    func normalizedTileRectsMapping() {
        let twoCols = LayoutEngine.computeLayout(
            windows: makeWindows(count: 2),
            bounds: landscapeBounds,
            mode: .columns,
            config: TilingConfig(outerPadding: 10, windowGap: 10)
        )
        let normTwo = LayoutEngine.normalizedTileRects(tileFrames: twoCols.tileFrames, in: landscapeBounds)
        #expect(normTwo.count == 2)
        #expect(normTwo[0].minX >= 0 && normTwo[0].maxX < normTwo[1].minX && normTwo[1].maxX <= 1.0)
        #expect(normTwo[0].height > 0.9 && normTwo[1].height > 0.9)

        let threeGrid = LayoutEngine.computeLayout(
            windows: makeWindows(count: 3),
            bounds: landscapeBounds,
            mode: .grid,
            config: TilingConfig(outerPadding: 10, windowGap: 10)
        )
        let normThree = LayoutEngine.normalizedTileRects(tileFrames: threeGrid.tileFrames, in: landscapeBounds)
        #expect(normThree.count == 3)
        #expect(normThree[0].height > normThree[1].height)
        #expect(normThree[1].maxY < normThree[2].minY)

        // Degenerate bounds fall back cleanly without dividing by zero
        let degenerate = LayoutEngine.normalizedTileRects(
            tileFrames: twoCols.tileFrames,
            in: Rect(x: 0, y: 0, width: 0, height: 0)
        )
        #expect(degenerate.count == 2)
        #expect(degenerate[0].width == 0.5 && degenerate[1].minX == 0.5)
    }
}
