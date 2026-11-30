import Foundation

/// Pure-Swift matching engine that maps saved WorkspaceSetup snapshots onto live displays and windows.
public enum SetupMatcher {
    /// Maps saved display snapshots one-to-one onto currently connected displays by ID, name, role, and form factor.
    public static func matchDisplays(
        snapshots: [SetupDisplaySnapshot],
        currentDisplays: [SetupDisplayDescriptor]
    ) -> [DisplayID: SetupDisplaySnapshot] {
        guard !snapshots.isEmpty, !currentDisplays.isEmpty else { return [:] }

        var matched: [DisplayID: SetupDisplaySnapshot] = [:]
        var usedSnapshotIndices: Set<Int> = []
        var usedDisplayIDs: Set<DisplayID> = []

        func claim(snapshotIndex: Int, displayID: DisplayID) {
            usedSnapshotIndices.insert(snapshotIndex)
            usedDisplayIDs.insert(displayID)
            matched[displayID] = snapshots[snapshotIndex]
        }

        // Pass 1: exact DisplayID match.
        for (idx, snapshot) in snapshots.enumerated() {
            if let display = currentDisplays.first(where: {
                !usedDisplayIDs.contains($0.id) && $0.id == snapshot.displayID
            }) {
                claim(snapshotIndex: idx, displayID: display.id)
            }
        }

        // Pass 2: case-insensitive display name match (tie-break by built-in and primary status).
        for (idx, snapshot) in snapshots.enumerated() where !usedSnapshotIndices.contains(idx) {
            let trimmedName = snapshot.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }
            let candidates = currentDisplays.filter {
                !usedDisplayIDs.contains($0.id)
                    && $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        .caseInsensitiveCompare(trimmedName) == .orderedSame
            }
            if let best = candidates.max(by: { lhs, rhs in
                let lhsRank = (lhs.isBuiltIn == snapshot.isBuiltIn ? 2 : 0) + (lhs.isPrimary == snapshot.isPrimary ? 1 : 0)
                let rhsRank = (rhs.isBuiltIn == snapshot.isBuiltIn ? 2 : 0) + (rhs.isPrimary == snapshot.isPrimary ? 1 : 0)
                return lhsRank < rhsRank
            }) {
                claim(snapshotIndex: idx, displayID: best.id)
            }
        }

        // Pass 3: exact (isPrimary, isBuiltIn, formFactor) match.
        for (idx, snapshot) in snapshots.enumerated() where !usedSnapshotIndices.contains(idx) {
            if let display = currentDisplays.first(where: {
                !usedDisplayIDs.contains($0.id)
                    && $0.isPrimary == snapshot.isPrimary
                    && $0.isBuiltIn == snapshot.isBuiltIn
                    && $0.formFactor == snapshot.formFactor
            }) {
                claim(snapshotIndex: idx, displayID: display.id)
            }
        }

        // Pass 4: same formFactor fallback, or 1-to-1 remaining fallback.
        for (idx, snapshot) in snapshots.enumerated() where !usedSnapshotIndices.contains(idx) {
            if let display = currentDisplays.first(where: {
                !usedDisplayIDs.contains($0.id) && $0.formFactor == snapshot.formFactor
            }) {
                claim(snapshotIndex: idx, displayID: display.id)
            }
        }

        let remainingSnapshots = snapshots.indices.filter { !usedSnapshotIndices.contains($0) }
        let remainingDisplays = currentDisplays.filter { !usedDisplayIDs.contains($0.id) }
        if remainingSnapshots.count == 1, remainingDisplays.count == 1,
           let snapIdx = remainingSnapshots.first,
           let disp = remainingDisplays.first
        {
            claim(snapshotIndex: snapIdx, displayID: disp.id)
        }

        return matched
    }

    /// Scores how well an open window matches a saved slot window requirement (`nil` if bundleID differs).
    public static func matchScore(
        matcher: SetupWindowMatcher,
        window: ManagedWindow,
        targetDisplayID: DisplayID
    ) -> Int? {
        guard !matcher.bundleID.isEmpty, window.bundleID == matcher.bundleID else {
            return nil
        }

        var score = 1
        let expected = matcher.titleHint.trimmingCharacters(in: .whitespacesAndNewlines)
        let actual = window.title.trimmingCharacters(in: .whitespacesAndNewlines)

        if !expected.isEmpty, !actual.isEmpty {
            let expectedLower = expected.lowercased()
            let actualLower = actual.lowercased()
            if actual == expected {
                score += 100
            } else if actualLower == expectedLower {
                score += 90
            } else if actualLower.contains(expectedLower) || expectedLower.contains(actualLower) {
                score += 60
            } else {
                let expectedTokens = Set(expectedLower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter { $0.count >= 2 })
                let actualTokens = Set(actualLower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter { $0.count >= 2 })
                if !expectedTokens.isEmpty, !expectedTokens.isDisjoint(with: actualTokens) {
                    score += 30
                }
            }
        }

        if window.displayID == targetDisplayID {
            score += 10
        }
        return score
    }

    /// Builds a deterministic one-to-one restoration plan mapping open windows and pending app launches.
    public static func buildRestorePlan(
        setup: WorkspaceSetup,
        currentDisplays: [SetupDisplayDescriptor],
        openWindows: [ManagedWindow],
        selfBundleID: String = RuleEngine.selfBundleID
    ) -> SetupRestorePlan {
        let displayMappings = matchDisplays(
            snapshots: setup.displays,
            currentDisplays: currentDisplays
        )

        struct Requirement {
            let displayID: DisplayID
            let slotIndex: Int
            let matcherIndex: Int
            let matcher: SetupWindowMatcher
            let makeActive: Bool
            let isManuallyStacked: Bool
        }

        struct Candidate {
            let reqIndex: Int
            let windowIndex: Int
            let score: Int
            let displayID: DisplayID
            let slotIndex: Int
            let matcherIndex: Int
            let windowID: WindowID
        }

        let orderedDisplayIDs = currentDisplays
            .map(\.id)
            .filter { displayMappings[$0] != nil }

        var requirements: [Requirement] = []
        for displayID in orderedDisplayIDs {
            guard let dispSnapshot = displayMappings[displayID],
                  dispSnapshot.isEnabled,
                  !dispSnapshot.layoutMode.isFreeMode
            else {
                continue
            }
            for (slotIdx, slot) in dispSnapshot.slots.enumerated() {
                for (matcherIdx, matcher) in slot.windows.enumerated() {
                    requirements.append(
                        Requirement(
                            displayID: displayID,
                            slotIndex: slotIdx,
                            matcherIndex: matcherIdx,
                            matcher: matcher,
                            makeActive: matcherIdx == slot.activeIndex,
                            isManuallyStacked: slot.isManuallyStacked
                        )
                    )
                }
            }
        }

        var candidates: [Candidate] = []
        for (reqIdx, req) in requirements.enumerated() {
            for (winIdx, win) in openWindows.enumerated() {
                guard let score = matchScore(
                    matcher: req.matcher,
                    window: win,
                    targetDisplayID: req.displayID
                ) else {
                    continue
                }
                candidates.append(
                    Candidate(
                        reqIndex: reqIdx,
                        windowIndex: winIdx,
                        score: score,
                        displayID: req.displayID,
                        slotIndex: req.slotIndex,
                        matcherIndex: req.matcherIndex,
                        windowID: win.id
                    )
                )
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.displayID != rhs.displayID { return lhs.displayID < rhs.displayID }
            if lhs.slotIndex != rhs.slotIndex { return lhs.slotIndex < rhs.slotIndex }
            if lhs.matcherIndex != rhs.matcherIndex { return lhs.matcherIndex < rhs.matcherIndex }
            return lhs.windowID < rhs.windowID
        }

        var assignedWindowByReq: [Int: ManagedWindow] = [:]
        var claimedReqIndices: Set<Int> = []
        var claimedWindowIndices: Set<Int> = []

        for candidate in candidates {
            guard !claimedReqIndices.contains(candidate.reqIndex),
                  !claimedWindowIndices.contains(candidate.windowIndex)
            else {
                continue
            }
            claimedReqIndices.insert(candidate.reqIndex)
            claimedWindowIndices.insert(candidate.windowIndex)
            assignedWindowByReq[candidate.reqIndex] = openWindows[candidate.windowIndex]
        }

        var reqIndexLookup: [String: Int] = [:]
        for (idx, req) in requirements.enumerated() {
            reqIndexLookup["\(req.displayID):\(req.slotIndex):\(req.matcherIndex)"] = idx
        }

        var resolvedSlotsByDisplay: [DisplayID: [TileSlot]] = [:]
        var windowDisplayMoves: [WindowID: DisplayID] = [:]
        var pendingTargets: [PendingSetupWindowTarget] = []

        for displayID in orderedDisplayIDs {
            guard let dispSnapshot = displayMappings[displayID],
                  dispSnapshot.isEnabled,
                  !dispSnapshot.layoutMode.isFreeMode
            else {
                continue
            }

            var resolvedSlots: [TileSlot] = []
            for (slotIdx, slot) in dispSnapshot.slots.enumerated() {
                var matchedIDs: [WindowID] = []
                var activeID: WindowID?

                for (matcherIdx, matcher) in slot.windows.enumerated() {
                    let key = "\(displayID):\(slotIdx):\(matcherIdx)"
                    guard let reqIdx = reqIndexLookup[key] else { continue }
                    if let window = assignedWindowByReq[reqIdx] {
                        matchedIDs.append(window.id)
                        if matcherIdx == slot.activeIndex {
                            activeID = window.id
                        }
                        if window.displayID != displayID {
                            windowDisplayMoves[window.id] = displayID
                        }
                    } else {
                        pendingTargets.append(
                            PendingSetupWindowTarget(
                                displayID: displayID,
                                slotIndex: slotIdx,
                                matcher: matcher,
                                makeActive: matcherIdx == slot.activeIndex,
                                isManuallyStacked: slot.isManuallyStacked
                            )
                        )
                    }
                }

                if !matchedIDs.isEmpty {
                    resolvedSlots.append(
                        TileSlot(
                            windowIDs: matchedIDs,
                            activeWindowID: activeID ?? matchedIDs.first,
                            isManuallyStacked: slot.isManuallyStacked && matchedIDs.count > 1
                        )
                    )
                }
            }

            resolvedSlotsByDisplay[displayID] = resolvedSlots
        }

        var missingBundleIDsToLaunch: [String] = []
        if setup.launchMissingApps {
            let openBundleIDs = Set(openWindows.compactMap(\.bundleID))
            var seenBundleIDs: Set<String> = []
            for target in pendingTargets {
                let bundleID = target.matcher.bundleID
                guard !bundleID.isEmpty,
                      bundleID != selfBundleID,
                      !openBundleIDs.contains(bundleID),
                      !seenBundleIDs.contains(bundleID)
                else {
                    continue
                }
                seenBundleIDs.insert(bundleID)
                missingBundleIDsToLaunch.append(bundleID)
            }
        }

        return SetupRestorePlan(
            displayMappings: displayMappings,
            resolvedSlotsByDisplay: resolvedSlotsByDisplay,
            windowDisplayMoves: windowDisplayMoves,
            pendingTargets: pendingTargets,
            missingBundleIDsToLaunch: missingBundleIDsToLaunch
        )
    }
}
