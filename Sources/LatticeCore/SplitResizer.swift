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
}
