import LatticeCore
import Testing

@Suite("MinSizeSolver")
struct MinSizeSolverTests {
    @Test("Redistributes remaining length proportionally when some slots hit minimum")
    func proportionalRedistribution() {
        let result = MinSizeSolver.distributeAxis(
            totalLength: 1000,
            gap: 10,
            weights: [1, 1, 1],
            minLengths: [500, 100, 100]
        )
        let lengths = try! #require(result)
        #expect(lengths.count == 3)
        #expect(lengths[0] == 500)
        #expect(lengths[1] == 240)
        #expect(lengths[2] == 240)
        #expect(lengths.reduce(0, +) + 20 == 1000)
    }

    @Test("Returns nil when minimum lengths exceed available axis length")
    func overflowReturnsNil() {
        let result = MinSizeSolver.distributeAxis(
            totalLength: 800,
            gap: 10,
            weights: [1, 1, 1],
            minLengths: [300, 300, 300]
        )
        #expect(result == nil)
    }

    @Test("LayoutEngine moves trailing windows to overflow when min sizes do not fit")
    func layoutEngineOverflow() {
        let bounds = Rect(x: 0, y: 0, width: 1000, height: 700)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, respectMinimumSizes: true)
        let windows = [
            ManagedWindow(id: 1, pid: 1, appName: "A", title: "1", frame: .zero, displayID: 1, knownMinSize: Size(width: 450, height: 300)),
            ManagedWindow(id: 2, pid: 2, appName: "B", title: "2", frame: .zero, displayID: 1, knownMinSize: Size(width: 450, height: 300)),
            ManagedWindow(id: 3, pid: 3, appName: "C", title: "3", frame: .zero, displayID: 1, knownMinSize: Size(width: 450, height: 300)),
        ]

        let result = LayoutEngine.computeLayout(
            windows: windows,
            bounds: bounds,
            mode: .columns,
            config: config
        )

        #expect(result.frames.count == 2)
        #expect(result.overflowWindowIDs == [3])
        #expect(result.frames[1]!.width >= 450)
        #expect(result.frames[2]!.width >= 450)
    }

    @Test("LayoutEngine ignores min sizes when respectMinimumSizes is false")
    func layoutEngineIgnoresMinSizeWhenDisabled() {
        let bounds = Rect(x: 0, y: 0, width: 1000, height: 700)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, respectMinimumSizes: false)
        let windows = [
            ManagedWindow(id: 1, pid: 1, appName: "A", title: "1", frame: .zero, displayID: 1, knownMinSize: Size(width: 450, height: 300)),
            ManagedWindow(id: 2, pid: 2, appName: "B", title: "2", frame: .zero, displayID: 1, knownMinSize: Size(width: 450, height: 300)),
            ManagedWindow(id: 3, pid: 3, appName: "C", title: "3", frame: .zero, displayID: 1, knownMinSize: Size(width: 450, height: 300)),
        ]

        let result = LayoutEngine.computeLayout(
            windows: windows,
            bounds: bounds,
            mode: .columns,
            config: config
        )

        #expect(result.frames.count == 3)
        #expect(result.overflowWindowIDs.isEmpty)
    }

    @Test("Oversized orthogonal min height does not collapse columns or grid to a single stack")
    func oversizedOrthogonalMinHeightDoesNotCollapseColumns() {
        let bounds = Rect(x: 0, y: 0, width: 2560, height: 1390)
        let config = TilingConfig(outerPadding: 10, windowGap: 10, respectMinimumSizes: true)
        let windows = [
            ManagedWindow(id: 1, pid: 1, appName: "ChatGPT", title: "1", frame: .zero, displayID: 3, knownMinSize: Size(width: 480, height: 1400)),
            ManagedWindow(id: 2, pid: 2, appName: "Safari", title: "2", frame: .zero, displayID: 3),
        ]

        for mode in [LayoutMode.columns, LayoutMode.grid] {
            let result = LayoutEngine.computeLayout(
                windows: windows,
                bounds: bounds,
                mode: mode,
                config: config
            )

            #expect(result.frames.count == 2)
            #expect(result.overflowWindowIDs.isEmpty)
            #expect(result.frames[1]!.width > 0)
            #expect(result.frames[2]!.width > 0)
            #expect(result.frames[1]!.width < 2000)
        }
    }
}
