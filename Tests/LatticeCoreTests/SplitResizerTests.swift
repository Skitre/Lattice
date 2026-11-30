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
}
