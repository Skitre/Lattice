import Foundation

/// Learned minimum window sizes per bundle identifier, observed when apps resist shrinking.
public struct MinimumSizeCache: Codable, Equatable, Sendable {
    public static let maxSaneMinWidth = 850.0
    public static let maxSaneMinHeight = 650.0

    public private(set) var entries: [String: Size]
    private var suspectCounts: [String: Int]

    enum CodingKeys: String, CodingKey {
        case entries
    }

    public init(entries: [String: Size] = [:]) {
        self.entries = Self.sanitized(entries)
        self.suspectCounts = [:]
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawEntries = try container.decodeIfPresent([String: Size].self, forKey: .entries) ?? [:]
        self.entries = Self.sanitized(rawEntries)
        self.suspectCounts = [:]
    }

    /// Strips implausible near-fullscreen dimensions that could otherwise poison tiling column/row counts.
    public static func sanitized(_ raw: [String: Size]) -> [String: Size] {
        var cleaned: [String: Size] = [:]
        for (bundleID, size) in raw {
            let validW = (size.width > 0 && size.width <= maxSaneMinWidth) ? size.width : 0
            let validH = (size.height > 0 && size.height <= maxSaneMinHeight) ? size.height : 0
            if validW > 0 || validH > 0 {
                cleaned[bundleID] = Size(width: validW, height: validH)
            }
        }
        return cleaned
    }

    public func minSize(for bundleID: String?) -> Size? {
        guard let bundleID else { return nil }
        return entries[bundleID]
    }

    /// Records a minimum size constraint when the actual post-resize frame stays larger than requested.
    /// Uses `confirmThreshold` to avoid falsely learning from one-off resize animations.
    @discardableResult
    public mutating func recordObservedBounceBack(
        bundleID: String?,
        requested: Rect,
        actual: Rect,
        tolerance: Double = 4.0,
        confirmThreshold: Int = 1
    ) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }

        let widthBounced = actual.width > requested.width + tolerance && actual.width <= Self.maxSaneMinWidth
        let heightBounced = actual.height > requested.height + tolerance && actual.height <= Self.maxSaneMinHeight
        guard widthBounced || heightBounced else {
            suspectCounts[bundleID] = 0
            return false
        }

        let hits = (suspectCounts[bundleID] ?? 0) + 1
        suspectCounts[bundleID] = hits
        guard hits >= max(1, confirmThreshold) else {
            return false
        }

        let existing = entries[bundleID] ?? .zero
        var updated = existing
        var changed = false

        if widthBounced {
            let observedWidth = actual.width.rounded()
            if observedWidth > updated.width {
                updated.width = observedWidth
                changed = true
            }
        }

        if heightBounced {
            let observedHeight = actual.height.rounded()
            if observedHeight > updated.height {
                updated.height = observedHeight
                changed = true
            }
        }

        if changed {
            entries[bundleID] = updated
        }
        return changed
    }

    public mutating func reset() {
        entries.removeAll()
        suspectCounts.removeAll()
    }
}
