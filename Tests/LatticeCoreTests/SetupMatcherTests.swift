import Foundation
import Testing
@testable import LatticeCore

@Suite("SetupMatcher & WorkspaceSetup Tests")
struct SetupMatcherTests {
    private func makeDisplay(
        id: DisplayID,
        name: String,
        isPrimary: Bool = false,
        isBuiltIn: Bool = false,
        formFactor: ScreenFormFactor = .standard
    ) -> SetupDisplayDescriptor {
        SetupDisplayDescriptor(
            id: id,
            name: name,
            isPrimary: isPrimary,
            isBuiltIn: isBuiltIn,
            formFactor: formFactor
        )
    }

    private func makeSnapshot(
        id: DisplayID,
        name: String,
        isPrimary: Bool = false,
        isBuiltIn: Bool = false,
        formFactor: ScreenFormFactor = .standard,
        layoutMode: LayoutMode = .columns,
        isEnabled: Bool = true,
        maxTiles: Int = 3,
        slots: [SetupTileSlot] = []
    ) -> SetupDisplaySnapshot {
        SetupDisplaySnapshot(
            displayID: id,
            displayName: name,
            isPrimary: isPrimary,
            isBuiltIn: isBuiltIn,
            formFactor: formFactor,
            layoutMode: layoutMode,
            isEnabled: isEnabled,
            maxTiles: maxTiles,
            splitWeights: SplitWeights(),
            slots: slots
        )
    }

    private func makeWindow(
        id: WindowID,
        bundleID: String,
        appName: String,
        title: String,
        displayID: DisplayID
    ) -> ManagedWindow {
        ManagedWindow(
            id: id,
            pid: Int32(1000 + id),
            bundleID: bundleID,
            appName: appName,
            title: title,
            frame: Rect(x: 0, y: 0, width: 800, height: 600),
            displayID: displayID
        )
    }

    @Test("Matches displays across ID changes by name and gracefully skips disconnected screens")
    func displayMatchingAndDisconnectedSkip() {
        let builtInSnap = makeSnapshot(id: 1, name: "Built-in Retina Display", isPrimary: true, isBuiltIn: true)
        let externalSnap = makeSnapshot(id: 99, name: "XG271Q", isPrimary: false, isBuiltIn: false)
        let thirdSnap = makeSnapshot(id: 100, name: "Projector", isPrimary: false, isBuiltIn: false)

        let currentDisplays = [
            makeDisplay(id: 1, name: "Built-in Retina Display", isPrimary: true, isBuiltIn: true),
            makeDisplay(id: 255, name: "xg271q", isPrimary: false, isBuiltIn: false),
        ]

        let mapped = SetupMatcher.matchDisplays(
            snapshots: [builtInSnap, externalSnap, thirdSnap],
            currentDisplays: currentDisplays
        )

        #expect(mapped.count == 2)
        #expect(mapped[1]?.displayName == "Built-in Retina Display")
        #expect(mapped[255]?.displayName == "XG271Q")
    }

    @Test("Global score assignment prevents generic slot from stealing exact title match")
    func globalTitleDisambiguationAndCrossDisplayMove() {
        let disp1 = makeDisplay(id: 1, name: "Main", isPrimary: true)
        let disp2 = makeDisplay(id: 2, name: "Side", isPrimary: false)

        let snap1 = makeSnapshot(
            id: 1,
            name: "Main",
            isPrimary: true,
            layoutMode: .columns,
            maxTiles: 2,
            slots: [
                // Generic matcher with empty titleHint appears first in Slot 0.
                SetupTileSlot(windows: [SetupWindowMatcher(bundleID: "com.apple.Terminal", appName: "Terminal", titleHint: "")]),
                // Specific matcher in Slot 1 must still claim the exact title window.
                SetupTileSlot(windows: [SetupWindowMatcher(bundleID: "com.apple.Terminal", appName: "Terminal", titleHint: "Lattice — zsh")]),
            ]
        )
        let snap2 = makeSnapshot(
            id: 2,
            name: "Side",
            layoutMode: .grid,
            maxTiles: 2,
            slots: [
                SetupTileSlot(
                    windows: [
                        SetupWindowMatcher(bundleID: "com.apple.Safari", appName: "Safari", titleHint: "Docs"),
                        SetupWindowMatcher(bundleID: "com.tencent.xinWeChat", appName: "WeChat", titleHint: ""),
                    ],
                    activeIndex: 1,
                    isManuallyStacked: true
                ),
            ]
        )

        let setup = WorkspaceSetup(name: "Coding", displays: [snap1, snap2])
        let windows = [
            makeWindow(id: 101, bundleID: "com.apple.Terminal", appName: "Terminal", title: "Lattice — zsh", displayID: 1),
            makeWindow(id: 102, bundleID: "com.apple.Terminal", appName: "Terminal", title: "htop", displayID: 1),
            // Safari is currently on Display 1 and should move to Display 2.
            makeWindow(id: 201, bundleID: "com.apple.Safari", appName: "Safari", title: "Apple Developer Docs", displayID: 1),
            makeWindow(id: 202, bundleID: "com.tencent.xinWeChat", appName: "WeChat", title: "WeChat", displayID: 2),
        ]

        let plan = SetupMatcher.buildRestorePlan(
            setup: setup,
            currentDisplays: [disp1, disp2],
            openWindows: windows
        )

        #expect(plan.resolvedSlotsByDisplay[1] == [
            TileSlot(windowIDs: [102], activeWindowID: 102),
            TileSlot(windowIDs: [101], activeWindowID: 101),
        ])
        #expect(plan.resolvedSlotsByDisplay[2] == [
            TileSlot(windowIDs: [201, 202], activeWindowID: 202, isManuallyStacked: true),
        ])
        #expect(plan.windowDisplayMoves == [201: 2])
        #expect(plan.missingBundleIDsToLaunch.isEmpty)
    }

    @Test("Builds deduplicated missing app launch list and honors launchMissingApps flag")
    func missingAppLaunchPlanning() {
        let disp = makeDisplay(id: 1, name: "Main", isPrimary: true)
        let snap = makeSnapshot(
            id: 1,
            name: "Main",
            isPrimary: true,
            slots: [
                SetupTileSlot(windows: [
                    SetupWindowMatcher(bundleID: "com.apple.Notes", appName: "Notes", titleHint: "Todo"),
                    SetupWindowMatcher(bundleID: "com.apple.Notes", appName: "Notes", titleHint: "Scratch"),
                ]),
                SetupTileSlot(windows: [
                    SetupWindowMatcher(bundleID: "com.apple.Safari", appName: "Safari", titleHint: "Search"),
                ]),
            ]
        )

        let autoLaunchSetup = WorkspaceSetup(name: "Auto", displays: [snap], launchMissingApps: true)
        let safariOpen = makeWindow(id: 301, bundleID: "com.apple.Safari", appName: "Safari", title: "Other Tab", displayID: 1)

        let planAuto = SetupMatcher.buildRestorePlan(
            setup: autoLaunchSetup,
            currentDisplays: [disp],
            openWindows: [safariOpen]
        )
        #expect(planAuto.missingBundleIDsToLaunch == ["com.apple.Notes"])
        #expect(planAuto.pendingTargets.count == 2)

        let noLaunchSetup = WorkspaceSetup(name: "Manual", displays: [snap], launchMissingApps: false)
        let planManual = SetupMatcher.buildRestorePlan(
            setup: noLaunchSetup,
            currentDisplays: [disp],
            openWindows: []
        )
        #expect(planManual.missingBundleIDsToLaunch.isEmpty)
        #expect(planManual.pendingTargets.count == 3)
    }

    @Test("applySetupSlots preserves slot 0 while gentle trailing reconcile keeps unlisted windows")
    func gentleKeepTrailingWindows() {
        var state = WorkspaceState(defaultLayoutMode: .columns, defaultMaxTiles: 3)
        state.setLayout(.columns, for: 1)
        state.setMaxTiles(3, for: 1)
        state.applySetupSlots([TileSlot(windowIDs: [10], activeWindowID: 10)], for: 1)

        var gentleConfig = TilingConfig(defaultMaxTiles: 3, fullScreenBehavior: .stack, newWindowPlacement: .mainTile)
        gentleConfig.newWindowPlacement = .lastTile

        state.reconcile(
            tileableWindowIDs: [10, 20, 30],
            for: 1,
            config: gentleConfig,
            allLiveWindowIDs: [10, 20, 30],
            onScreenWindowIDs: [10, 20, 30]
        )

        let slots = state.workspace(for: 1).tiles
        #expect(slots.first?.activeWindowID == 10)
        #expect(slots.map(\.activeWindowID) == [10, 20, 30])
    }

    @Test("placeWindow inserts newly launched window into reserved setup slot")
    func placeWindowForPendingSetupTarget() {
        var state = WorkspaceState(defaultLayoutMode: .columns, defaultMaxTiles: 3)
        state.setLayout(.columns, for: 1)
        state.setMaxTiles(3, for: 1)
        state.applySetupSlots([
            TileSlot(windowIDs: [10], activeWindowID: 10),
            TileSlot(windowIDs: [20], activeWindowID: 20),
        ], for: 1)

        state.placeWindow(
            99,
            on: 1,
            preferredSlot: 1,
            stackIfOccupied: true,
            makeActive: true,
            config: TilingConfig(defaultMaxTiles: 3)
        )

        let ws = state.workspace(for: 1)
        #expect(ws.tiles.count == 2)
        #expect(ws.tiles[1].windowIDs == [20, 99])
        #expect(ws.tiles[1].activeWindowID == 99)
        #expect(ws.tiles[1].isManuallyStacked)
    }

    @Test("WorkspaceSetup Codable round-trip preserves fields and shortcuts")
    func workspaceSetupCodableRoundTrip() throws {
        let setup = WorkspaceSetup(
            name: "Dev",
            iconName: "terminal",
            displays: [makeSnapshot(id: 1, name: "Main", isPrimary: true)],
            launchMissingApps: false,
            shortcut: ShortcutCombo(keyCode: 15, modifiers: ShortcutCombo.controlFlag | ShortcutCombo.optionFlag)
        )
        let data = try JSONEncoder().encode([setup])
        let decoded = try JSONDecoder().decode([WorkspaceSetup].self, from: data)
        #expect(decoded == [setup])
    }
}
