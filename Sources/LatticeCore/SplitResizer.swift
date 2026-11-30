import Foundation

/// Identifies which border(s) of a tiled window are being resized.
public struct ResizeEdges: OptionSet, Equatable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let left = ResizeEdges(rawValue: 1 << 0)
    public static let right = ResizeEdges(rawValue: 1 << 1)
    public static let top = ResizeEdges(rawValue: 1 << 2)
    public static let bottom = ResizeEdges(rawValue: 1 << 3)
}

/// Orientation of an internal shared divider between tiled slots.
public enum DividerAxis: String, Equatable, Sendable {
    /// Vertical line dividing left and right tiles (dragged horizontally).
    case vertical
    /// Horizontal line dividing top and bottom tiles (dragged vertically).
    case horizontal
}

/// Identifies which split weight parameter(s) a divider controls.
public enum DividerKind: Equatable, Hashable, Sendable {
    case columnPair(leftIndex: Int, rightIndex: Int, count: Int)
    case rowPair(topIndex: Int, bottomIndex: Int, count: Int)
    case sideMainVertical
    case sideMainHorizontal
    case dualMainBand
    case sideStackPair(topIndex: Int, bottomIndex: Int, count: Int)
}

/// Interactive internal divider sitting in the gap between adjacent tiled slots (AX top-left coordinates).
public struct TileDivider: Equatable, Identifiable, Sendable {
    public let id: String
    public let displayID: DisplayID
    public let axis: DividerAxis
    public let kind: DividerKind
    /// Interactive grab area centered on the gap in AX coordinates.
    public let hitRectAX: Rect
    /// Center coordinate of the gap along the draggable axis (`x` for `.vertical`, `y` for `.horizontal`).
    public let centerAxisPosition: Double
    /// Tile indices on the left (vertical) or top (horizontal) side of the divider.
    public let leadingSlotIndices: [Int]
    /// Tile indices on the right (vertical) or bottom (horizontal) side of the divider.
    public let trailingSlotIndices: [Int]

    public init(
        id: String,
        displayID: DisplayID,
        axis: DividerAxis,
        kind: DividerKind,
        hitRectAX: Rect,
        centerAxisPosition: Double,
        leadingSlotIndices: [Int],
        trailingSlotIndices: [Int]
    ) {
        self.id = id
        self.displayID = displayID
        self.axis = axis
        self.kind = kind
        self.hitRectAX = hitRectAX
        self.centerAxisPosition = centerAxisPosition
        self.leadingSlotIndices = leadingSlotIndices
        self.trailingSlotIndices = trailingSlotIndices
    }
}

/// One-time pre-tuck target for a hidden stacked background window during live divider resizing.
public struct BackgroundTuckSpec: Equatable, Sendable {
    public let windowID: WindowID
    public let slotIndex: Int
    public let safeOrigin: Point
    public let targetSize: Size
    public let slotBounds: Rect
    public let anchorRight: Bool
    public let anchorBottom: Bool
    /// When `rMin ∩ rMax` is disjoint or too narrow (e.g. translating ultrawide middle slot),
    /// the window is still shrunk once to `targetSize` and kept inside its live tile via cheap
    /// position-only updates (zero per-frame `setSize` reflows).
    public let requiresDynamicPositioning: Bool
    /// True when the window's initial tile frame is already strictly contained inside `rMin ∩ rMax`
    /// (e.g. starting at the minimum bound and dragging outward), so zero pre-tuck IPCs are needed
    /// yet the window should still stay excluded from live drag pushes and restore on `mouseUp`.
    public let alreadyParked: Bool

    public init(
        windowID: WindowID,
        slotIndex: Int,
        safeOrigin: Point,
        targetSize: Size,
        slotBounds: Rect,
        anchorRight: Bool,
        anchorBottom: Bool,
        requiresDynamicPositioning: Bool = false,
        alreadyParked: Bool = false
    ) {
        self.windowID = windowID
        self.slotIndex = slotIndex
        self.safeOrigin = safeOrigin
        self.targetSize = targetSize
        self.slotBounds = slotBounds
        self.anchorRight = anchorRight
        self.anchorBottom = anchorBottom
        self.requiresDynamicPositioning = requiresDynamicPositioning
        self.alreadyParked = alreadyParked
    }
}

/// Translates live user edge-resize gestures on a tiled window into updated split weights.
public enum SplitResizer {
    private static let minPairFraction = 0.15

    public static func detectResizedEdges(
        oldFrame: Rect,
        newFrame: Rect,
        threshold: Double = 1.0
    ) -> ResizeEdges {
        var edges: ResizeEdges = []
        let dLeft = abs(newFrame.minX - oldFrame.minX)
        let dRight = abs(newFrame.maxX - oldFrame.maxX)
        if dLeft > threshold || dRight > threshold {
            edges.insert(dLeft >= dRight ? .left : .right)
        }

        let dTop = abs(newFrame.minY - oldFrame.minY)
        let dBottom = abs(newFrame.maxY - oldFrame.maxY)
        if dTop > threshold || dBottom > threshold {
            edges.insert(dTop >= dBottom ? .top : .bottom)
        }
        return edges
    }

    public static func projectedFrame(
        anchorFrame: Rect,
        edges: ResizeEdges,
        deltaX: Double,
        deltaY: Double
    ) -> Rect {
        var x = anchorFrame.x
        var y = anchorFrame.y
        var w = anchorFrame.width
        var h = anchorFrame.height

        if edges.contains(.left) {
            let clampedW = max(80.0, anchorFrame.width - deltaX)
            x = anchorFrame.maxX - clampedW
            w = clampedW
        } else if edges.contains(.right) {
            w = max(80.0, anchorFrame.width + deltaX)
        }

        if edges.contains(.top) {
            let clampedH = max(80.0, anchorFrame.height - deltaY)
            y = anchorFrame.maxY - clampedH
            h = clampedH
        } else if edges.contains(.bottom) {
            h = max(80.0, anchorFrame.height + deltaY)
        }

        return Rect(x: x, y: y, width: w, height: h)
    }

    public static func applyResize(
        workspace: DisplayWorkspace,
        tileFrames: [Rect],
        resizedSlotIndex: Int,
        oldFrame: Rect,
        newFrame: Rect,
        innerBounds: Rect,
        gap: Double,
        edgeThreshold: Double = 4.0
    ) -> SplitWeights? {
        guard tileFrames.indices.contains(resizedSlotIndex),
              tileFrames.count >= 2,
              innerBounds.width > 10,
              innerBounds.height > 10
        else {
            return nil
        }

        let effectiveMode = LayoutEngine.effectiveLayoutMode(workspace.layoutMode, for: innerBounds)
        if effectiveMode == .free {
            return nil
        }
        let formFactor = LayoutEngine.screenFormFactor(for: innerBounds)
        var weights = workspace.splitWeights

        let dLeft = newFrame.minX - oldFrame.minX
        let dRight = newFrame.maxX - oldFrame.maxX
        let dTop = newFrame.minY - oldFrame.minY
        let dBottom = newFrame.maxY - oldFrame.maxY

        var changed = false

        switch effectiveMode {
        case .columns:
            changed = applyColumnResize(
                weights: &weights,
                tileFrames: tileFrames,
                slotIndex: resizedSlotIndex,
                dLeft: dLeft,
                dRight: dRight,
                edgeThreshold: edgeThreshold
            )

        case .rows:
            changed = applyRowResize(
                weights: &weights,
                tileFrames: tileFrames,
                slotIndex: resizedSlotIndex,
                dTop: dTop,
                dBottom: dBottom,
                edgeThreshold: edgeThreshold
            )

        case .side:
            switch formFactor {
            case .portrait:
                changed = applyTopMainBottomGridResize(
                    weights: &weights,
                    tileFrames: tileFrames,
                    slotIndex: resizedSlotIndex,
                    dLeft: dLeft,
                    dRight: dRight,
                    dTop: dTop,
                    dBottom: dBottom,
                    newFrame: newFrame,
                    innerBounds: innerBounds,
                    gap: gap,
                    edgeThreshold: edgeThreshold
                )
            case .ultrawide:
                if tileFrames.count == 2 {
                    changed = applyColumnResize(
                        weights: &weights,
                        tileFrames: tileFrames,
                        slotIndex: resizedSlotIndex,
                        dLeft: dLeft,
                        dRight: dRight,
                        edgeThreshold: edgeThreshold
                    )
                } else {
                    changed = applyDualMainRightStackResize(
                        weights: &weights,
                        tileFrames: tileFrames,
                        slotIndex: resizedSlotIndex,
                        dLeft: dLeft,
                        dRight: dRight,
                        dTop: dTop,
                        dBottom: dBottom,
                        newFrame: newFrame,
                        innerBounds: innerBounds,
                        gap: gap,
                        edgeThreshold: edgeThreshold
                    )
                }
            case .standard:
                changed = applyLeftMainRightStackResize(
                    weights: &weights,
                    tileFrames: tileFrames,
                    slotIndex: resizedSlotIndex,
                    dLeft: dLeft,
                    dRight: dRight,
                    dTop: dTop,
                    dBottom: dBottom,
                    newFrame: newFrame,
                    innerBounds: innerBounds,
                    gap: gap,
                    edgeThreshold: edgeThreshold
                )
            }

        case .grid:
            if tileFrames.count == 2 {
                if formFactor == .portrait {
                    changed = applyRowResize(
                        weights: &weights,
                        tileFrames: tileFrames,
                        slotIndex: resizedSlotIndex,
                        dTop: dTop,
                        dBottom: dBottom,
                        edgeThreshold: edgeThreshold
                    )
                } else {
                    changed = applyColumnResize(
                        weights: &weights,
                        tileFrames: tileFrames,
                        slotIndex: resizedSlotIndex,
                        dLeft: dLeft,
                        dRight: dRight,
                        edgeThreshold: edgeThreshold
                    )
                }
            } else if tileFrames.count == 3 {
                if formFactor == .portrait {
                    changed = applyTopMainBottomGridResize(
                        weights: &weights,
                        tileFrames: tileFrames,
                        slotIndex: resizedSlotIndex,
                        dLeft: dLeft,
                        dRight: dRight,
                        dTop: dTop,
                        dBottom: dBottom,
                        newFrame: newFrame,
                        innerBounds: innerBounds,
                        gap: gap,
                        edgeThreshold: edgeThreshold
                    )
                } else {
                    changed = applyLeftMainRightStackResize(
                        weights: &weights,
                        tileFrames: tileFrames,
                        slotIndex: resizedSlotIndex,
                        dLeft: dLeft,
                        dRight: dRight,
                        dTop: dTop,
                        dBottom: dBottom,
                        newFrame: newFrame,
                        innerBounds: innerBounds,
                        gap: gap,
                        edgeThreshold: edgeThreshold
                    )
                }
            } else {
                changed = applyMultiRowGridResize(
                    weights: &weights,
                    tileFrames: tileFrames,
                    slotIndex: resizedSlotIndex,
                    dLeft: dLeft,
                    dRight: dRight,
                    dTop: dTop,
                    dBottom: dBottom,
                    innerBounds: innerBounds,
                    edgeThreshold: edgeThreshold
                )
            }
        case .free:
            return nil
        }

        return changed ? weights : nil
    }

    private static func applyColumnResize(
        weights: inout SplitWeights,
        tileFrames: [Rect],
        slotIndex: Int,
        dLeft: Double,
        dRight: Double,
        edgeThreshold: Double
    ) -> Bool {
        var cols = SplitWeights.normalized(weights.columnWeights, count: tileFrames.count)
        var changed = false
        if abs(dRight) > edgeThreshold, slotIndex < tileFrames.count - 1 {
            changed = adjustPair(
                weights: &cols,
                leftIndex: slotIndex,
                rightIndex: slotIndex + 1,
                leftLength: tileFrames[slotIndex].width,
                rightLength: tileFrames[slotIndex + 1].width,
                delta: dRight
            )
        } else if abs(dLeft) > edgeThreshold, slotIndex > 0 {
            changed = adjustPair(
                weights: &cols,
                leftIndex: slotIndex - 1,
                rightIndex: slotIndex,
                leftLength: tileFrames[slotIndex - 1].width,
                rightLength: tileFrames[slotIndex].width,
                delta: dLeft
            )
        }
        if changed { weights.columnWeights = cols }
        return changed
    }

    private static func applyRowResize(
        weights: inout SplitWeights,
        tileFrames: [Rect],
        slotIndex: Int,
        dTop: Double,
        dBottom: Double,
        edgeThreshold: Double
    ) -> Bool {
        var rows = SplitWeights.normalized(weights.rowWeights, count: tileFrames.count)
        var changed = false
        if abs(dBottom) > edgeThreshold, slotIndex < tileFrames.count - 1 {
            changed = adjustPair(
                weights: &rows,
                leftIndex: slotIndex,
                rightIndex: slotIndex + 1,
                leftLength: tileFrames[slotIndex].height,
                rightLength: tileFrames[slotIndex + 1].height,
                delta: dBottom
            )
        } else if abs(dTop) > edgeThreshold, slotIndex > 0 {
            changed = adjustPair(
                weights: &rows,
                leftIndex: slotIndex - 1,
                rightIndex: slotIndex,
                leftLength: tileFrames[slotIndex - 1].height,
                rightLength: tileFrames[slotIndex].height,
                delta: dTop
            )
        }
        if changed { weights.rowWeights = rows }
        return changed
    }

    private static func applyLeftMainRightStackResize(
        weights: inout SplitWeights,
        tileFrames: [Rect],
        slotIndex: Int,
        dLeft: Double,
        dRight: Double,
        dTop: Double,
        dBottom: Double,
        newFrame: Rect,
        innerBounds: Rect,
        gap: Double,
        edgeThreshold: Double
    ) -> Bool {
        let availableWidth = max(1, innerBounds.width - max(0, gap))
        var changed = false

        if slotIndex == 0 {
            if abs(dRight) > edgeThreshold {
                weights.sideMainRatio = clamp(newFrame.width / availableWidth, min: 0.25, max: 0.78)
                changed = true
            }
        } else {
            if abs(dLeft) > edgeThreshold {
                let mainWidth = newFrame.minX - max(0, gap) - innerBounds.minX
                weights.sideMainRatio = clamp(mainWidth / availableWidth, min: 0.25, max: 0.78)
                changed = true
            }

            let stackCount = tileFrames.count - 1
            if stackCount >= 2 {
                var stackWeights = SplitWeights.normalized(weights.sideStackWeights, count: stackCount)
                let stackIndex = slotIndex - 1
                var stackChanged = false

                if abs(dBottom) > edgeThreshold, stackIndex < stackCount - 1 {
                    stackChanged = adjustPair(
                        weights: &stackWeights,
                        leftIndex: stackIndex,
                        rightIndex: stackIndex + 1,
                        leftLength: tileFrames[slotIndex].height,
                        rightLength: tileFrames[slotIndex + 1].height,
                        delta: dBottom
                    )
                } else if abs(dTop) > edgeThreshold, stackIndex > 0 {
                    stackChanged = adjustPair(
                        weights: &stackWeights,
                        leftIndex: stackIndex - 1,
                        rightIndex: stackIndex,
                        leftLength: tileFrames[slotIndex - 1].height,
                        rightLength: tileFrames[slotIndex].height,
                        delta: dTop
                    )
                }
                if stackChanged {
                    weights.sideStackWeights = stackWeights
                    changed = true
                }
            }
        }
        return changed
    }

    private static func applyDualMainRightStackResize(
        weights: inout SplitWeights,
        tileFrames: [Rect],
        slotIndex: Int,
        dLeft: Double,
        dRight: Double,
        dTop: Double,
        dBottom: Double,
        newFrame: Rect,
        innerBounds: Rect,
        gap: Double,
        edgeThreshold: Double
    ) -> Bool {
        let availableWidth = max(1, innerBounds.width - max(0, gap))
        var changed = false

        if slotIndex == 0 && abs(dRight) > edgeThreshold {
            var pair = SplitWeights.normalized(weights.columnWeights, count: 2)
            if adjustPair(
                weights: &pair,
                leftIndex: 0,
                rightIndex: 1,
                leftLength: tileFrames[0].width,
                rightLength: tileFrames[1].width,
                delta: dRight
            ) {
                weights.columnWeights = pair
                changed = true
            }
        } else if slotIndex == 1 {
            if abs(dLeft) > edgeThreshold {
                var pair = SplitWeights.normalized(weights.columnWeights, count: 2)
                if adjustPair(
                    weights: &pair,
                    leftIndex: 0,
                    rightIndex: 1,
                    leftLength: tileFrames[0].width,
                    rightLength: tileFrames[1].width,
                    delta: dLeft
                ) {
                    weights.columnWeights = pair
                    changed = true
                }
            }
            if abs(dRight) > edgeThreshold {
                let bandWidth = newFrame.maxX - innerBounds.minX
                let desiredBandRatio = clamp(bandWidth / availableWidth, min: 0.60, max: 0.80)
                weights.sideMainRatio = clamp(desiredBandRatio - 0.14, min: 0.25, max: 0.78)
                changed = true
            }
        } else if slotIndex >= 2 {
            if abs(dLeft) > edgeThreshold {
                let bandWidth = newFrame.minX - max(0, gap) - innerBounds.minX
                let desiredBandRatio = clamp(bandWidth / availableWidth, min: 0.60, max: 0.80)
                weights.sideMainRatio = clamp(desiredBandRatio - 0.14, min: 0.25, max: 0.78)
                changed = true
            }
            let stackCount = tileFrames.count - 2
            if stackCount >= 2 {
                var stackWeights = SplitWeights.normalized(weights.sideStackWeights, count: stackCount)
                let stackIndex = slotIndex - 2
                var stackChanged = false
                if abs(dBottom) > edgeThreshold, stackIndex < stackCount - 1 {
                    stackChanged = adjustPair(
                        weights: &stackWeights,
                        leftIndex: stackIndex,
                        rightIndex: stackIndex + 1,
                        leftLength: tileFrames[slotIndex].height,
                        rightLength: tileFrames[slotIndex + 1].height,
                        delta: dBottom
                    )
                } else if abs(dTop) > edgeThreshold, stackIndex > 0 {
                    stackChanged = adjustPair(
                        weights: &stackWeights,
                        leftIndex: stackIndex - 1,
                        rightIndex: stackIndex,
                        leftLength: tileFrames[slotIndex - 1].height,
                        rightLength: tileFrames[slotIndex].height,
                        delta: dTop
                    )
                }
                if stackChanged {
                    weights.sideStackWeights = stackWeights
                    changed = true
                }
            }
        }
        return changed
    }

    private static func applyTopMainBottomGridResize(
        weights: inout SplitWeights,
        tileFrames: [Rect],
        slotIndex: Int,
        dLeft: Double,
        dRight: Double,
        dTop: Double,
        dBottom: Double,
        newFrame: Rect,
        innerBounds: Rect,
        gap: Double,
        edgeThreshold: Double
    ) -> Bool {
        let availableHeight = max(1, innerBounds.height - max(0, gap))
        var changed = false

        if slotIndex == 0 {
            if abs(dBottom) > edgeThreshold {
                weights.sideMainRatio = clamp(newFrame.height / availableHeight, min: 0.25, max: 0.78)
                changed = true
            }
            return changed
        }

        let bottomIdx = slotIndex - 1
        let bottomCount = tileFrames.count - 1

        if bottomCount <= 2 {
            if abs(dTop) > edgeThreshold {
                let topHeight = newFrame.minY - max(0, gap) - innerBounds.minY
                weights.sideMainRatio = clamp(topHeight / availableHeight, min: 0.25, max: 0.78)
                changed = true
            }
            if bottomCount == 2 {
                var cols = SplitWeights.normalized(weights.columnWeights, count: 2)
                if bottomIdx == 0, abs(dRight) > edgeThreshold,
                   adjustPair(weights: &cols, leftIndex: 0, rightIndex: 1, leftLength: tileFrames[1].width, rightLength: tileFrames[2].width, delta: dRight)
                {
                    weights.columnWeights = cols
                    changed = true
                } else if bottomIdx == 1, abs(dLeft) > edgeThreshold,
                   adjustPair(weights: &cols, leftIndex: 0, rightIndex: 1, leftLength: tileFrames[1].width, rightLength: tileFrames[2].width, delta: dLeft)
                {
                    weights.columnWeights = cols
                    changed = true
                }
            }
            return changed
        }

        // 3 or 4 bottom slots split into 2 rows
        let firstRowCount = Int(ceil(Double(bottomCount) / 2.0))
        let isFirstBottomRow = bottomIdx < firstRowCount
        if isFirstBottomRow, abs(dTop) > edgeThreshold {
            let topHeight = newFrame.minY - max(0, gap) - innerBounds.minY
            weights.sideMainRatio = clamp(topHeight / availableHeight, min: 0.25, max: 0.78)
            changed = true
        }
        return changed
    }

    private static func applyMultiRowGridResize(
        weights: inout SplitWeights,
        tileFrames: [Rect],
        slotIndex: Int,
        dLeft: Double,
        dRight: Double,
        dTop: Double,
        dBottom: Double,
        innerBounds: Rect,
        edgeThreshold: Double
    ) -> Bool {
        let rowCounts = LayoutEngine.gridRowCounts(itemCount: tileFrames.count, bounds: innerBounds)
        guard let (rowIdx, colIdx) = locate(slotIndex: slotIndex, in: rowCounts) else {
            return false
        }
        let colsInRow = rowCounts[rowIdx]
        var changed = false

        if colsInRow >= 2 {
            var cols = SplitWeights.normalized(weights.columnWeights, count: colsInRow)
            var colChanged = false
            if abs(dRight) > edgeThreshold, colIdx < colsInRow - 1 {
                colChanged = adjustPair(
                    weights: &cols,
                    leftIndex: colIdx,
                    rightIndex: colIdx + 1,
                    leftLength: tileFrames[slotIndex].width,
                    rightLength: tileFrames[slotIndex + 1].width,
                    delta: dRight
                )
            } else if abs(dLeft) > edgeThreshold, colIdx > 0 {
                colChanged = adjustPair(
                    weights: &cols,
                    leftIndex: colIdx - 1,
                    rightIndex: colIdx,
                    leftLength: tileFrames[slotIndex - 1].width,
                    rightLength: tileFrames[slotIndex].width,
                    delta: dLeft
                )
            }
            if colChanged {
                weights.columnWeights = cols
                changed = true
            }
        }

        if rowCounts.count >= 2 {
            var rows = SplitWeights.normalized(weights.rowWeights, count: rowCounts.count)
            var rowChanged = false
            let rowRepresentative = rowStartIndex(row: rowIdx, rowCounts: rowCounts)

            if abs(dBottom) > edgeThreshold, rowIdx < rowCounts.count - 1 {
                let nextRowRep = rowStartIndex(row: rowIdx + 1, rowCounts: rowCounts)
                rowChanged = adjustPair(
                    weights: &rows,
                    leftIndex: rowIdx,
                    rightIndex: rowIdx + 1,
                    leftLength: tileFrames[rowRepresentative].height,
                    rightLength: tileFrames[nextRowRep].height,
                    delta: dBottom
                )
            } else if abs(dTop) > edgeThreshold, rowIdx > 0 {
                let prevRowRep = rowStartIndex(row: rowIdx - 1, rowCounts: rowCounts)
                rowChanged = adjustPair(
                    weights: &rows,
                    leftIndex: rowIdx - 1,
                    rightIndex: rowIdx,
                    leftLength: tileFrames[prevRowRep].height,
                    rightLength: tileFrames[rowRepresentative].height,
                    delta: dTop
                )
            }
            if rowChanged {
                weights.rowWeights = rows
                changed = true
            }
        }

        return changed
    }

    private static func adjustPair(
        weights: inout [Double],
        leftIndex: Int,
        rightIndex: Int,
        leftLength: Double,
        rightLength: Double,
        delta: Double
    ) -> Bool {
        guard weights.indices.contains(leftIndex), weights.indices.contains(rightIndex) else {
            return false
        }
        let pairLength = leftLength + rightLength
        guard pairLength > 40 else { return false }

        let pairWeightSum = weights[leftIndex] + weights[rightIndex]
        let newLeftLen = clamp(
            leftLength + delta,
            min: pairLength * minPairFraction,
            max: pairLength * (1.0 - minPairFraction)
        )
        let newLeftFrac = newLeftLen / pairLength
        weights[leftIndex] = pairWeightSum * newLeftFrac
        weights[rightIndex] = pairWeightSum * (1.0 - newLeftFrac)
        return true
    }

    private static func locate(slotIndex: Int, in rowCounts: [Int]) -> (row: Int, col: Int)? {
        var cursor = 0
        for (rowIdx, count) in rowCounts.enumerated() {
            if slotIndex < cursor + count {
                return (rowIdx, slotIndex - cursor)
            }
            cursor += count
        }
        return nil
    }

    private static func rowStartIndex(row: Int, rowCounts: [Int]) -> Int {
        rowCounts.prefix(row).reduce(0, +)
    }

    private static func clamp(_ value: Double, min minVal: Double, max maxVal: Double) -> Double {
        Swift.min(maxVal, Swift.max(minVal, value))
    }

    // MARK: - Interactive Dividers & Background Stack Pre-Tucking

    /// Computes all internal shared dividers between adjacent tiled slots on a display.
    public static func computeDividers(
        workspace: DisplayWorkspace,
        tileFrames: [Rect],
        bounds: Rect,
        config: TilingConfig
    ) -> [TileDivider] {
        guard workspace.zoomedWindowID == nil,
              tileFrames.count >= 2,
              bounds.width > 20,
              bounds.height > 20
        else {
            return []
        }

        let effectiveMode = LayoutEngine.effectiveLayoutMode(workspace.layoutMode, for: bounds)
        if effectiveMode == .free {
            return []
        }

        let padding = max(0, config.outerPadding)
        let inner = bounds.insetBy(dx: padding, dy: padding)
        guard inner.width > 20, inner.height > 20 else { return [] }

        let formFactor = LayoutEngine.screenFormFactor(for: bounds)
        let gap = max(0, config.windowGap)
        let thickness = dividerHitThickness(gap: gap)
        let displayID = workspace.displayID
        var dividers: [TileDivider] = []

        func appendVertical(
            idSuffix: String,
            kind: DividerKind,
            leftMaxX: Double,
            rightMinX: Double,
            spanMinY: Double,
            spanMaxY: Double,
            leading: [Int],
            trailing: [Int]
        ) {
            let spanH = spanMaxY - spanMinY
            guard spanH > 32 else { return }
            let trim = min(18.0, spanH * 0.15)
            let centerX = (leftMaxX + rightMinX) * 0.5
            let hitRect = Rect(
                x: (centerX - thickness * 0.5).rounded(),
                y: (spanMinY + trim).rounded(),
                width: thickness.rounded(),
                height: max(20.0, (spanH - trim * 2).rounded())
            )
            dividers.append(
                TileDivider(
                    id: "\(displayID):\(idSuffix)",
                    displayID: displayID,
                    axis: .vertical,
                    kind: kind,
                    hitRectAX: hitRect,
                    centerAxisPosition: centerX,
                    leadingSlotIndices: leading,
                    trailingSlotIndices: trailing
                )
            )
        }

        func appendHorizontal(
            idSuffix: String,
            kind: DividerKind,
            topMaxY: Double,
            bottomMinY: Double,
            spanMinX: Double,
            spanMaxX: Double,
            leading: [Int],
            trailing: [Int]
        ) {
            let spanW = spanMaxX - spanMinX
            guard spanW > 32 else { return }
            let trim = min(18.0, spanW * 0.15)
            let centerY = (topMaxY + bottomMinY) * 0.5
            let hitRect = Rect(
                x: (spanMinX + trim).rounded(),
                y: (centerY - thickness * 0.5).rounded(),
                width: max(20.0, (spanW - trim * 2).rounded()),
                height: thickness.rounded()
            )
            dividers.append(
                TileDivider(
                    id: "\(displayID):\(idSuffix)",
                    displayID: displayID,
                    axis: .horizontal,
                    kind: kind,
                    hitRectAX: hitRect,
                    centerAxisPosition: centerY,
                    leadingSlotIndices: leading,
                    trailingSlotIndices: trailing
                )
            )
        }

        func addColumnsDividers() {
            for idx in 0..<(tileFrames.count - 1) {
                let left = tileFrames[idx]
                let right = tileFrames[idx + 1]
                appendVertical(
                    idSuffix: "col-\(idx)-\(idx + 1)",
                    kind: .columnPair(leftIndex: idx, rightIndex: idx + 1, count: tileFrames.count),
                    leftMaxX: left.maxX,
                    rightMinX: right.minX,
                    spanMinY: min(left.minY, right.minY),
                    spanMaxY: max(left.maxY, right.maxY),
                    leading: [idx],
                    trailing: [idx + 1]
                )
            }
        }

        func addRowsDividers() {
            for idx in 0..<(tileFrames.count - 1) {
                let top = tileFrames[idx]
                let bottom = tileFrames[idx + 1]
                appendHorizontal(
                    idSuffix: "row-\(idx)-\(idx + 1)",
                    kind: .rowPair(topIndex: idx, bottomIndex: idx + 1, count: tileFrames.count),
                    topMaxY: top.maxY,
                    bottomMinY: bottom.minY,
                    spanMinX: min(top.minX, bottom.minX),
                    spanMaxX: max(top.maxX, bottom.maxX),
                    leading: [idx],
                    trailing: [idx + 1]
                )
            }
        }

        func addLeftMainRightStackDividers() {
            let main = tileFrames[0]
            let rightSlots = Array(1..<tileFrames.count)
            let firstRight = tileFrames[1]
            appendVertical(
                idSuffix: "side-main-v",
                kind: .sideMainVertical,
                leftMaxX: main.maxX,
                rightMinX: firstRight.minX,
                spanMinY: main.minY,
                spanMaxY: main.maxY,
                leading: [0],
                trailing: rightSlots
            )
            let stackCount = tileFrames.count - 1
            if stackCount >= 2 {
                for j in 0..<(stackCount - 1) {
                    let topIdx = 1 + j
                    let bottomIdx = 2 + j
                    let top = tileFrames[topIdx]
                    let bottom = tileFrames[bottomIdx]
                    appendHorizontal(
                        idSuffix: "side-stack-\(j)-\(j + 1)",
                        kind: .sideStackPair(topIndex: j, bottomIndex: j + 1, count: stackCount),
                        topMaxY: top.maxY,
                        bottomMinY: bottom.minY,
                        spanMinX: min(top.minX, bottom.minX),
                        spanMaxX: max(top.maxX, bottom.maxX),
                        leading: [topIdx],
                        trailing: [bottomIdx]
                    )
                }
            }
        }

        func addTopMainBottomGridDividers() {
            let top = tileFrames[0]
            let bottomSlots = Array(1..<tileFrames.count)
            let firstBottom = tileFrames[1]
            appendHorizontal(
                idSuffix: "side-main-h",
                kind: .sideMainHorizontal,
                topMaxY: top.maxY,
                bottomMinY: firstBottom.minY,
                spanMinX: top.minX,
                spanMaxX: top.maxX,
                leading: [0],
                trailing: bottomSlots
            )

            let bottomCount = tileFrames.count - 1
            if bottomCount == 2 {
                let left = tileFrames[1]
                let right = tileFrames[2]
                appendVertical(
                    idSuffix: "portrait-bottom-col-0-1",
                    kind: .columnPair(leftIndex: 0, rightIndex: 1, count: 2),
                    leftMaxX: left.maxX,
                    rightMinX: right.minX,
                    spanMinY: min(left.minY, right.minY),
                    spanMaxY: max(left.maxY, right.maxY),
                    leading: [1],
                    trailing: [2]
                )
            } else if bottomCount >= 3 {
                let firstRowCount = Int(ceil(Double(bottomCount) / 2.0))
                let secondRowCount = bottomCount - firstRowCount
                let row0Indices = (0..<firstRowCount).map { 1 + $0 }
                let row1Indices = (0..<secondRowCount).map { 1 + firstRowCount + $0 }
                if let firstR0 = row0Indices.first, let firstR1 = row1Indices.first {
                    appendHorizontal(
                        idSuffix: "portrait-bottom-row-0-1",
                        kind: .rowPair(topIndex: 0, bottomIndex: 1, count: 2),
                        topMaxY: tileFrames[firstR0].maxY,
                        bottomMinY: tileFrames[firstR1].minY,
                        spanMinX: inner.minX,
                        spanMaxX: inner.maxX,
                        leading: row0Indices,
                        trailing: row1Indices
                    )
                }
                if firstRowCount == secondRowCount && firstRowCount >= 2 {
                    for c in 0..<(firstRowCount - 1) {
                        let lead = [row0Indices[c], row1Indices[c]]
                        let trail = [row0Indices[c + 1], row1Indices[c + 1]]
                        appendVertical(
                            idSuffix: "portrait-bottom-col-\(c)-\(c + 1)",
                            kind: .columnPair(leftIndex: c, rightIndex: c + 1, count: firstRowCount),
                            leftMaxX: tileFrames[row0Indices[c]].maxX,
                            rightMinX: tileFrames[row0Indices[c + 1]].minX,
                            spanMinY: tileFrames[row0Indices[c]].minY,
                            spanMaxY: tileFrames[row1Indices[c]].maxY,
                            leading: lead,
                            trailing: trail
                        )
                    }
                } else {
                    for c in 0..<(firstRowCount - 1) {
                        let leftIdx = row0Indices[c]
                        let rightIdx = row0Indices[c + 1]
                        appendVertical(
                            idSuffix: "portrait-bottom-r0-col-\(c)-\(c + 1)",
                            kind: .columnPair(leftIndex: c, rightIndex: c + 1, count: firstRowCount),
                            leftMaxX: tileFrames[leftIdx].maxX,
                            rightMinX: tileFrames[rightIdx].minX,
                            spanMinY: tileFrames[leftIdx].minY,
                            spanMaxY: tileFrames[leftIdx].maxY,
                            leading: [leftIdx],
                            trailing: [rightIdx]
                        )
                    }
                }
            }
        }

        switch effectiveMode {
        case .columns:
            addColumnsDividers()

        case .rows:
            addRowsDividers()

        case .side:
            switch formFactor {
            case .portrait:
                addTopMainBottomGridDividers()
            case .ultrawide:
                if tileFrames.count == 2 {
                    addColumnsDividers()
                } else {
                    let main0 = tileFrames[0]
                    let main1 = tileFrames[1]
                    appendVertical(
                        idSuffix: "uw-main-pair",
                        kind: .columnPair(leftIndex: 0, rightIndex: 1, count: 2),
                        leftMaxX: main0.maxX,
                        rightMinX: main1.minX,
                        spanMinY: main0.minY,
                        spanMaxY: main0.maxY,
                        leading: [0],
                        trailing: [1]
                    )

                    let stackSlots = Array(2..<tileFrames.count)
                    let firstStack = tileFrames[2]
                    appendVertical(
                        idSuffix: "uw-band-v",
                        kind: .dualMainBand,
                        leftMaxX: main1.maxX,
                        rightMinX: firstStack.minX,
                        spanMinY: main1.minY,
                        spanMaxY: main1.maxY,
                        leading: [0, 1],
                        trailing: stackSlots
                    )

                    let stackCount = tileFrames.count - 2
                    if stackCount >= 2 {
                        for j in 0..<(stackCount - 1) {
                            let topIdx = 2 + j
                            let bottomIdx = 3 + j
                            let top = tileFrames[topIdx]
                            let bottom = tileFrames[bottomIdx]
                            appendHorizontal(
                                idSuffix: "uw-stack-\(j)-\(j + 1)",
                                kind: .sideStackPair(topIndex: j, bottomIndex: j + 1, count: stackCount),
                                topMaxY: top.maxY,
                                bottomMinY: bottom.minY,
                                spanMinX: min(top.minX, bottom.minX),
                                spanMaxX: max(top.maxX, bottom.maxX),
                                leading: [topIdx],
                                trailing: [bottomIdx]
                            )
                        }
                    }
                }
            case .standard:
                addLeftMainRightStackDividers()
            }

        case .grid:
            if tileFrames.count == 2 {
                if formFactor == .portrait {
                    addRowsDividers()
                } else {
                    addColumnsDividers()
                }
            } else if tileFrames.count == 3 {
                if formFactor == .portrait {
                    addTopMainBottomGridDividers()
                } else {
                    addLeftMainRightStackDividers()
                }
            } else {
                let rowCounts = LayoutEngine.gridRowCounts(itemCount: tileFrames.count, bounds: inner)
                var rowIndices: [[Int]] = []
                var cursor = 0
                for count in rowCounts {
                    rowIndices.append(Array(cursor..<(cursor + count)))
                    cursor += count
                }

                // Horizontal dividers between adjacent rows.
                for r in 0..<(rowIndices.count - 1) {
                    guard let topRep = rowIndices[r].first,
                          let bottomRep = rowIndices[r + 1].first
                    else { continue }
                    appendHorizontal(
                        idSuffix: "grid-row-\(r)-\(r + 1)",
                        kind: .rowPair(topIndex: r, bottomIndex: r + 1, count: rowIndices.count),
                        topMaxY: tileFrames[topRep].maxY,
                        bottomMinY: tileFrames[bottomRep].minY,
                        spanMinX: inner.minX,
                        spanMaxX: inner.maxX,
                        leading: rowIndices[r],
                        trailing: rowIndices[r + 1]
                    )
                }

                // Vertical dividers between adjacent columns.
                let uniformCols = Set(rowCounts).count == 1 ? rowCounts.first : nil
                if let cols = uniformCols, cols >= 2 {
                    for c in 0..<(cols - 1) {
                        let lead = rowIndices.map { $0[c] }
                        let trail = rowIndices.map { $0[c + 1] }
                        guard let topLeft = lead.first, let bottomLeft = lead.last, let topRight = trail.first else {
                            continue
                        }
                        appendVertical(
                            idSuffix: "grid-col-\(c)-\(c + 1)",
                            kind: .columnPair(leftIndex: c, rightIndex: c + 1, count: cols),
                            leftMaxX: tileFrames[topLeft].maxX,
                            rightMinX: tileFrames[topRight].minX,
                            spanMinY: tileFrames[topLeft].minY,
                            spanMaxY: tileFrames[bottomLeft].maxY,
                            leading: lead,
                            trailing: trail
                        )
                    }
                } else {
                    for (r, indices) in rowIndices.enumerated() where indices.count >= 2 {
                        for c in 0..<(indices.count - 1) {
                            let leftIdx = indices[c]
                            let rightIdx = indices[c + 1]
                            appendVertical(
                                idSuffix: "grid-r\(r)-col-\(c)-\(c + 1)",
                                kind: .columnPair(leftIndex: c, rightIndex: c + 1, count: indices.count),
                                leftMaxX: tileFrames[leftIdx].maxX,
                                rightMinX: tileFrames[rightIdx].minX,
                                spanMinY: tileFrames[leftIdx].minY,
                                spanMaxY: tileFrames[leftIdx].maxY,
                                leading: [leftIdx],
                                trailing: [rightIdx]
                            )
                        }
                    }
                }
            }

        case .free:
            return []
        }

        return dividers
    }

    /// Computes updated `SplitWeights` when dragging `divider` directly to `axisPosition` (AX X or Y).
    public static func applyDividerDrag(
        divider: TileDivider,
        workspace: DisplayWorkspace,
        initialTileFrames: [Rect],
        axisPosition: Double,
        innerBounds: Rect,
        gap: Double
    ) -> SplitWeights? {
        guard initialTileFrames.count >= 2,
              innerBounds.width > 10,
              innerBounds.height > 10
        else {
            return nil
        }

        var weights = workspace.splitWeights
        let safeGap = max(0, gap)
        let halfGap = safeGap * 0.5

        switch divider.kind {
        case let .columnPair(leftIndex, rightIndex, count):
            guard let leadSlot = divider.leadingSlotIndices.first,
                  let trailSlot = divider.trailingSlotIndices.first,
                  initialTileFrames.indices.contains(leadSlot),
                  initialTileFrames.indices.contains(trailSlot)
            else {
                return nil
            }
            let leftStart = initialTileFrames[leadSlot].minX
            let rightEnd = initialTileFrames[trailSlot].maxX
            let pairLength = rightEnd - leftStart - safeGap
            guard pairLength > 40 else { return nil }

            var cols = SplitWeights.normalized(weights.columnWeights, count: count)
            guard cols.indices.contains(leftIndex), cols.indices.contains(rightIndex) else { return nil }
            let pairWeightSum = cols[leftIndex] + cols[rightIndex]
            let newLeftLen = clamp(
                axisPosition - halfGap - leftStart,
                min: pairLength * minPairFraction,
                max: pairLength * (1.0 - minPairFraction)
            )
            let newLeftFrac = newLeftLen / pairLength
            cols[leftIndex] = pairWeightSum * newLeftFrac
            cols[rightIndex] = pairWeightSum * (1.0 - newLeftFrac)
            weights.columnWeights = cols
            return weights

        case let .rowPair(topIndex, bottomIndex, count):
            guard let leadSlot = divider.leadingSlotIndices.first,
                  let trailSlot = divider.trailingSlotIndices.first,
                  initialTileFrames.indices.contains(leadSlot),
                  initialTileFrames.indices.contains(trailSlot)
            else {
                return nil
            }
            let topStart = initialTileFrames[leadSlot].minY
            let bottomEnd = initialTileFrames[trailSlot].maxY
            let pairLength = bottomEnd - topStart - safeGap
            guard pairLength > 40 else { return nil }

            var rows = SplitWeights.normalized(weights.rowWeights, count: count)
            guard rows.indices.contains(topIndex), rows.indices.contains(bottomIndex) else { return nil }
            let pairWeightSum = rows[topIndex] + rows[bottomIndex]
            let newTopLen = clamp(
                axisPosition - halfGap - topStart,
                min: pairLength * minPairFraction,
                max: pairLength * (1.0 - minPairFraction)
            )
            let newTopFrac = newTopLen / pairLength
            rows[topIndex] = pairWeightSum * newTopFrac
            rows[bottomIndex] = pairWeightSum * (1.0 - newTopFrac)
            weights.rowWeights = rows
            return weights

        case .sideMainVertical:
            let availableWidth = max(1, innerBounds.width - safeGap)
            let mainWidth = axisPosition - halfGap - innerBounds.minX
            weights.sideMainRatio = clamp(mainWidth / availableWidth, min: 0.25, max: 0.78)
            return weights

        case .sideMainHorizontal:
            let availableHeight = max(1, innerBounds.height - safeGap)
            let topHeight = axisPosition - halfGap - innerBounds.minY
            weights.sideMainRatio = clamp(topHeight / availableHeight, min: 0.25, max: 0.78)
            return weights

        case .dualMainBand:
            let availableWidth = max(1, innerBounds.width - safeGap)
            let bandWidth = axisPosition - halfGap - innerBounds.minX
            let desiredBandRatio = clamp(bandWidth / availableWidth, min: 0.60, max: 0.80)
            weights.sideMainRatio = clamp(desiredBandRatio - 0.14, min: 0.25, max: 0.78)
            return weights

        case let .sideStackPair(topIndex, bottomIndex, count):
            guard let leadSlot = divider.leadingSlotIndices.first,
                  let trailSlot = divider.trailingSlotIndices.first,
                  initialTileFrames.indices.contains(leadSlot),
                  initialTileFrames.indices.contains(trailSlot)
            else {
                return nil
            }
            let topStart = initialTileFrames[leadSlot].minY
            let bottomEnd = initialTileFrames[trailSlot].maxY
            let pairLength = bottomEnd - topStart - safeGap
            guard pairLength > 40 else { return nil }

            var stack = SplitWeights.normalized(weights.sideStackWeights, count: count)
            guard stack.indices.contains(topIndex), stack.indices.contains(bottomIndex) else { return nil }
            let pairWeightSum = stack[topIndex] + stack[bottomIndex]
            let newTopLen = clamp(
                axisPosition - halfGap - topStart,
                min: pairLength * minPairFraction,
                max: pairLength * (1.0 - minPairFraction)
            )
            let newTopFrac = newTopLen / pairLength
            stack[topIndex] = pairWeightSum * newTopFrac
            stack[bottomIndex] = pairWeightSum * (1.0 - newTopFrac)
            weights.sideStackWeights = stack
            return weights
        }
    }

    /// Computes the two extreme `SplitWeights` achievable by dragging `divider` to its min/max bounds.
    public static func extremeWeightBounds(
        for divider: TileDivider,
        workspace: DisplayWorkspace,
        initialTileFrames: [Rect],
        innerBounds: Rect,
        gap: Double
    ) -> (minWeights: SplitWeights, maxWeights: SplitWeights)? {
        guard let minW = applyDividerDrag(
            divider: divider,
            workspace: workspace,
            initialTileFrames: initialTileFrames,
            axisPosition: -1_000_000.0,
            innerBounds: innerBounds,
            gap: gap
        ),
            let maxW = applyDividerDrag(
                divider: divider,
                workspace: workspace,
                initialTileFrames: initialTileFrames,
                axisPosition: 1_000_000.0,
                innerBounds: innerBounds,
                gap: gap
            )
        else {
            return nil
        }
        return (minW, maxW)
    }

    /// Computes one-time safe pre-tuck targets (`rMin ∩ rMax`) for hidden stacked background windows
    /// in slots affected by dragging `divider`, ensuring background siblings stay strictly covered
    /// behind active windows throughout the entire drag with zero per-frame IPC overhead.
    public static func computeBackgroundTuckSpecs(
        divider: TileDivider,
        workspace: DisplayWorkspace,
        initialTileFrames: [Rect],
        windowLookup: [WindowID: ManagedWindow],
        bounds: Rect,
        config: TilingConfig,
        excludingWindowIDs: Set<WindowID> = []
    ) -> [BackgroundTuckSpec] {
        let padding = max(0, config.outerPadding)
        let inner = bounds.insetBy(dx: padding, dy: padding)
        guard let extremes = extremeWeightBounds(
            for: divider,
            workspace: workspace,
            initialTileFrames: initialTileFrames,
            innerBounds: inner,
            gap: max(0, config.windowGap)
        ) else {
            return []
        }

        var wsMin = workspace
        wsMin.splitWeights = extremes.minWeights
        let minResult = LayoutEngine.computeWorkspaceLayout(
            workspace: wsMin,
            windowLookup: windowLookup,
            bounds: bounds,
            config: config
        )

        var wsMax = workspace
        wsMax.splitWeights = extremes.maxWeights
        let maxResult = LayoutEngine.computeWorkspaceLayout(
            workspace: wsMax,
            windowLookup: windowLookup,
            bounds: bounds,
            config: config
        )

        var specs: [BackgroundTuckSpec] = []

        // Inspect ALL slots on the display (not only leading/trailing) because MinSizeSolver locking
        // or shared columnWeights in multi-row grids can also shift/resize indirect slots.
        for slotIdx in workspace.tiles.indices {
            guard initialTileFrames.indices.contains(slotIdx),
                  minResult.tileFrames.indices.contains(slotIdx),
                  maxResult.tileFrames.indices.contains(slotIdx)
            else {
                continue
            }

            let slot = workspace.tiles[slotIdx]
            let bgWindowIDs = slot.windowIDs.filter {
                $0 != slot.activeWindowID && !excludingWindowIDs.contains($0)
            }
            guard !bgWindowIDs.isEmpty else { continue }

            let rInit = initialTileFrames[slotIdx]
            let rMin = minResult.tileFrames[slotIdx]
            let rMax = maxResult.tileFrames[slotIdx]
            if rMin.approximatelyEquals(rMax, tolerance: 1.0)
                && rInit.approximatelyEquals(rMin, tolerance: 1.0)
            {
                continue
            }

            let anchorRight = abs(rMin.maxX - rMax.maxX) <= 1.5 && abs(rMin.minX - rMax.minX) > 1.5
            let anchorBottom = abs(rMin.maxY - rMax.maxY) <= 1.5 && abs(rMin.minY - rMax.minY) > 1.5

            let safeOrigin: Point
            let targetW: Double
            let targetH: Double
            let requiresDynamicPositioning: Bool
            let alreadyParked: Bool

            if let safeRect = rMin.intersection(rMax),
               safeRect.width >= 20.0,
               safeRect.height >= 20.0
            {
                targetW = max(20.0, min(rInit.width, floor(safeRect.width)))
                targetH = max(20.0, min(rInit.height, floor(safeRect.height)))
                safeOrigin = Point(
                    x: safeRect.minX.rounded(),
                    y: safeRect.minY.rounded()
                )
                requiresDynamicPositioning = false
                alreadyParked = safeRect.contains(rInit, tolerance: 1.5)
            } else {
                // Disjoint / translating slot (e.g., ultrawide Slot 1 with skewed column weights):
                // shrink once to the smallest frame across the drag range and follow via cheap setPosition-only shifts.
                targetW = max(20.0, floor(min(rInit.width, min(rMin.width, rMax.width))))
                targetH = max(20.0, floor(min(rInit.height, min(rMin.height, rMax.height))))
                safeOrigin = Point(
                    x: rInit.minX.rounded(),
                    y: rInit.minY.rounded()
                )
                requiresDynamicPositioning = true
                alreadyParked = false
            }

            for bgID in bgWindowIDs {
                specs.append(
                    BackgroundTuckSpec(
                        windowID: bgID,
                        slotIndex: slotIdx,
                        safeOrigin: safeOrigin,
                        targetSize: Size(width: targetW, height: targetH),
                        slotBounds: rInit,
                        anchorRight: anchorRight,
                        anchorBottom: anchorBottom,
                        requiresDynamicPositioning: requiresDynamicPositioning,
                        alreadyParked: alreadyParked
                    )
                )
            }
        }

        return specs
    }

    /// Computes the minimal clamped origin to keep a dynamically-positioned tucked window
    /// strictly inside `liveTileFrame` using cheap position-only updates (zero `setSize` reflows).
    /// Returns `nil` if the window is already fully contained inside `liveTileFrame`.
    public static func clampedTuckOrigin(
        currentOrigin: Point,
        tuckedSize: Size,
        within liveTileFrame: Rect,
        tolerance: Double = 1.0
    ) -> Point? {
        let currentRect = Rect(origin: currentOrigin, size: tuckedSize)
        if liveTileFrame.contains(currentRect, tolerance: tolerance) {
            return nil
        }

        let maxX = max(liveTileFrame.minX, liveTileFrame.maxX - tuckedSize.width)
        let maxY = max(liveTileFrame.minY, liveTileFrame.maxY - tuckedSize.height)
        let nextX = clamp(currentOrigin.x, min: liveTileFrame.minX, max: maxX).rounded()
        let nextY = clamp(currentOrigin.y, min: liveTileFrame.minY, max: maxY).rounded()
        let candidate = Point(x: nextX, y: nextY)
        if abs(candidate.x - currentOrigin.x) <= 0.5 && abs(candidate.y - currentOrigin.y) <= 0.5 {
            return nil
        }
        return candidate
    }

    /// Computes one-time safe pre-tuck specs for a native window edge/corner resize gesture.
    public static func computeBackgroundTuckSpecsForEdgeResize(
        workspace: DisplayWorkspace,
        initialTileFrames: [Rect],
        resizedSlotIndex: Int,
        edges: ResizeEdges,
        windowLookup: [WindowID: ManagedWindow],
        bounds: Rect,
        config: TilingConfig,
        excludingWindowIDs: Set<WindowID> = []
    ) -> [BackgroundTuckSpec] {
        let allDividers = computeDividers(
            workspace: workspace,
            tileFrames: initialTileFrames,
            bounds: bounds,
            config: config
        )

        var matchingDividers: [TileDivider] = []
        for divider in allDividers {
            switch divider.axis {
            case .vertical:
                if (edges.contains(.right) && divider.leadingSlotIndices.contains(resizedSlotIndex))
                    || (edges.contains(.left) && divider.trailingSlotIndices.contains(resizedSlotIndex))
                {
                    matchingDividers.append(divider)
                }
            case .horizontal:
                if (edges.contains(.bottom) && divider.leadingSlotIndices.contains(resizedSlotIndex))
                    || (edges.contains(.top) && divider.trailingSlotIndices.contains(resizedSlotIndex))
                {
                    matchingDividers.append(divider)
                }
            }
        }

        guard !matchingDividers.isEmpty else { return [] }

        // Merge specs per windowID by taking the tighter size & combining anchors for corner drags.
        var merged: [WindowID: BackgroundTuckSpec] = [:]
        var order: [WindowID] = []
        for divider in matchingDividers {
            let specs = computeBackgroundTuckSpecs(
                divider: divider,
                workspace: workspace,
                initialTileFrames: initialTileFrames,
                windowLookup: windowLookup,
                bounds: bounds,
                config: config,
                excludingWindowIDs: excludingWindowIDs
            )
            for spec in specs {
                if let existing = merged[spec.windowID] {
                    merged[spec.windowID] = BackgroundTuckSpec(
                        windowID: spec.windowID,
                        slotIndex: spec.slotIndex,
                        safeOrigin: Point(
                            x: max(existing.safeOrigin.x, spec.safeOrigin.x),
                            y: max(existing.safeOrigin.y, spec.safeOrigin.y)
                        ),
                        targetSize: Size(
                            width: min(existing.targetSize.width, spec.targetSize.width),
                            height: min(existing.targetSize.height, spec.targetSize.height)
                        ),
                        slotBounds: existing.slotBounds,
                        anchorRight: existing.anchorRight || spec.anchorRight,
                        anchorBottom: existing.anchorBottom || spec.anchorBottom,
                        requiresDynamicPositioning: existing.requiresDynamicPositioning || spec.requiresDynamicPositioning,
                        alreadyParked: existing.alreadyParked && spec.alreadyParked
                    )
                } else {
                    merged[spec.windowID] = spec
                    order.append(spec.windowID)
                }
            }
        }
        return order.compactMap { merged[$0] }
    }

    private static func dividerHitThickness(gap: Double) -> Double {
        if gap >= 8.0 {
            return gap + 2.0
        }
        if gap >= 4.0 {
            return max(8.0, gap + 2.0)
        }
        return 6.0
    }
}
