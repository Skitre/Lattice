import LatticeCore
import Testing

@Suite("RuleEngine")
struct RuleEngineTests {
    private func standardWindow(
        id: WindowID = 10,
        bundleID: String? = "com.apple.Terminal",
        title: String = "zsh",
        frame: Rect = Rect(x: 0, y: 0, width: 800, height: 600),
        role: String = "AXWindow",
        subrole: String? = "AXStandardWindow",
        isResizable: Bool = true,
        isMinimized: Bool = false,
        isFullScreen: Bool = false
    ) -> ManagedWindow {
        ManagedWindow(
            id: id,
            pid: 42,
            bundleID: bundleID,
            appName: "Terminal",
            title: title,
            frame: frame,
            displayID: 1,
            role: role,
            subrole: subrole,
            isResizable: isResizable,
            isMinimized: isMinimized,
            isFullScreen: isFullScreen
        )
    }

    @Test("Classifies normal resizable window as tileable")
    func standardTileable() {
        let win = standardWindow()
        #expect(RuleEngine.classify(win, userRules: [], tempFloatingIDs: []) == .tileable)
    }

    @Test("Filters non-standard, non-resizable, minimized, fullscreen, tiny, and self windows")
    func builtInFilters() {
        #expect(RuleEngine.classify(standardWindow(bundleID: RuleEngine.selfBundleID), userRules: [], tempFloatingIDs: []) == .floating(.selfApp))
        #expect(RuleEngine.classify(standardWindow(bundleID: "com.apple.Spotlight"), userRules: [], tempFloatingIDs: []) == .floating(.systemOverlay))
        #expect(RuleEngine.classify(standardWindow(subrole: "AXDialog"), userRules: [], tempFloatingIDs: []) == .floating(.nonStandardWindow))
        #expect(RuleEngine.classify(standardWindow(isResizable: false), userRules: [], tempFloatingIDs: []) == .floating(.notResizable))
        #expect(RuleEngine.classify(standardWindow(isMinimized: true), userRules: [], tempFloatingIDs: []) == .floating(.minimized))
        #expect(RuleEngine.classify(standardWindow(isFullScreen: true), userRules: [], tempFloatingIDs: []) == .floating(.fullScreen))
        #expect(RuleEngine.classify(standardWindow(frame: Rect(x: 0, y: 0, width: 90, height: 90)), userRules: [], tempFloatingIDs: []) == .floating(.tooSmallPopup))
    }

    @Test("Evaluates user float rules with optional titleContains and enabled flag")
    func userRulesAndTempFloat() {
        let appRule = FloatRule(bundleID: "com.apple.Terminal", appName: "Terminal", titleContains: nil, isEnabled: true)
        let disabledRule = FloatRule(bundleID: "com.apple.Terminal", appName: "Terminal", titleContains: nil, isEnabled: false)
        let titleRule = FloatRule(bundleID: "com.apple.Terminal", appName: "Terminal", titleContains: "settings", isEnabled: true)

        #expect(RuleEngine.classify(standardWindow(), userRules: [appRule], tempFloatingIDs: []) == .floating(.userRule))
        #expect(RuleEngine.classify(standardWindow(), userRules: [disabledRule], tempFloatingIDs: []) == .tileable)
        #expect(RuleEngine.classify(standardWindow(title: "User Settings"), userRules: [titleRule], tempFloatingIDs: []) == .floating(.userRule))
        #expect(RuleEngine.classify(standardWindow(title: "zsh"), userRules: [titleRule], tempFloatingIDs: []) == .tileable)
        #expect(RuleEngine.classify(standardWindow(id: 77), userRules: [], tempFloatingIDs: [77]) == .floating(.temporaryFloat))
    }

    @Test("Evaluates multiple titleContains rules for the same bundleID independently")
    func multipleTitleRulesPerApp() {
        let rules = [
            FloatRule(bundleID: "com.openai.codex", appName: "ChatGPT", titleContains: "  设置 ", isEnabled: true),
            FloatRule(bundleID: "com.openai.codex", appName: "ChatGPT", titleContains: "小窗", isEnabled: true),
        ]

        let settingsWin = standardWindow(id: 1, bundleID: "com.openai.codex", title: "ChatGPT 设置")
        let miniWin = standardWindow(id: 2, bundleID: "com.openai.codex", title: "快速小窗")
        let mainWin = standardWindow(id: 3, bundleID: "com.openai.codex", title: "主对话窗口")

        #expect(RuleEngine.classify(settingsWin, userRules: rules, tempFloatingIDs: []) == .floating(.userRule))
        #expect(RuleEngine.classify(miniWin, userRules: rules, tempFloatingIDs: []) == .floating(.userRule))
        #expect(RuleEngine.classify(mainWin, userRules: rules, tempFloatingIDs: []) == .tileable)
    }
}
