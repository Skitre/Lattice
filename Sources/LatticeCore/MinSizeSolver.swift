import Foundation

/// Solves 1D proportional space distribution under per-slot minimum length constraints.
public enum MinSizeSolver {
    /// Distributes `totalLength` across `N` slots separated by `gap`.
    /// Returns `nil` when `totalLength` cannot satisfy all minimum lengths plus gaps.
    public static func distributeAxis(
        totalLength: Double,
        gap: Double,
        weights: [Double],
        minLengths: [Double]
    ) -> [Double]? {
        let count = weights.count
        guard count > 0, count == minLengths.count else { return [] }

        let totalGap = max(0, gap) * Double(count - 1)
        let available = totalLength - totalGap
        guard available > 0 else { return nil }

        let sanitizedMins = minLengths.map { max(0, $0) }
        let minSum = sanitizedMins.reduce(0, +)
        if minSum > available + 0.5 {
            return nil
        }

        let sanitizedWeights: [Double] = {
            let positive = weights.map { max(0, $0) }
            let sum = positive.reduce(0, +)
            return sum > 0 ? positive : Array(repeating: 1.0, count: count)
        }()

        var locked = Array(repeating: false, count: count)
        var lengths = Array(repeating: 0.0, count: count)
        var remainingSpace = available

        while true {
            var newlyLocked = false
            let unlockedIndices = (0..<count).filter { !locked[$0] }
            guard !unlockedIndices.isEmpty else { break }

            let weightSum = unlockedIndices.reduce(0.0) { $0 + sanitizedWeights[$1] }
            for idx in unlockedIndices {
                let share = weightSum > 0
                    ? remainingSpace * (sanitizedWeights[idx] / weightSum)
                    : remainingSpace / Double(unlockedIndices.count)

                if share < sanitizedMins[idx] {
                    locked[idx] = true
                    lengths[idx] = sanitizedMins[idx]
                    remainingSpace -= sanitizedMins[idx]
                    newlyLocked = true
                }
            }

            if !newlyLocked {
                for idx in unlockedIndices {
                    let share = weightSum > 0
                        ? remainingSpace * (sanitizedWeights[idx] / weightSum)
                        : remainingSpace / Double(unlockedIndices.count)
                    lengths[idx] = share
                }
                break
            }
        }

        // Round to whole points while keeping total sum aligned to rounded available space.
        let targetAvailable = max(0, (totalLength.rounded() - totalGap.rounded()))
        var rounded = lengths.map { max(0, $0.rounded()) }
        var diff = targetAvailable - rounded.reduce(0, +)

        if abs(diff) >= 1 {
            // Adjust unlocked slots first, then any slot without violating min length if possible.
            let candidateOrder = (0..<count).reversed().filter { !locked[$0] } + Array((0..<count).reversed())
            for idx in candidateOrder {
                if abs(diff) < 1 { break }
                if diff > 0 {
                    rounded[idx] += diff
                    diff = 0
                } else {
                    let maxShrink = max(0, rounded[idx] - sanitizedMins[idx].rounded())
                    let shrink = min(maxShrink, -diff)
                    rounded[idx] -= shrink
                    diff += shrink
                }
            }
            if abs(diff) >= 1, let lastIdx = (0..<count).last {
                rounded[lastIdx] = max(0, rounded[lastIdx] + diff)
            }
        }

        return rounded
    }
}
