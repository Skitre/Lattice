import AppKit
import LatticeCore
import LatticeOrchestrator
import LatticeSystem
import Observation
import SwiftUI

@MainActor
@Observable
final class SettingsViewModel {
    var launchAtLogin: Bool
    var runningApps: [(bundleID: String, appName: String)] = []

    var selectedRuleBundleID: String = ""
    var newRuleTitleKeyword: String = ""
    var editingRuleID: UUID?
    var editingRuleTitleKeyword: String = ""

    var recordingAction: HotKeyAction?
    var recorderHint: String?
    private var keyMonitor: Any?

    init() {
        self.launchAtLogin = LaunchAtLogin.isEnabled
    }

    func refresh(controller: TilingController) {
        launchAtLogin = LaunchAtLogin.isEnabled
        runningApps = controller.runningRegularApps()
        if selectedRuleBundleID.isEmpty || !runningApps.contains(where: { $0.bundleID == selectedRuleBundleID }) {
            selectedRuleBundleID = runningApps.first?.bundleID ?? ""
        }
        controller.refreshShortcutConflicts()
        controller.refreshStageManagerStatus()
    }

    func startRecording(_ action: HotKeyAction, controller: TilingController) {
        stopRecording(controller: controller)
        recordingAction = action
        recorderHint = "请直接按下新快捷键（例如 ⌃⌥K），按 ⌫ 清空绑定，按 Esc 取消录制"
        controller.suspendHotKeysForRecording(true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            let keyCode = UInt32(event.keyCode)
            let rawFlags = UInt64(event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue)
            let handled = MainActor.assumeIsolated {
                self?.handleRecordedKey(keyCode: keyCode, rawFlags: rawFlags, controller: controller) ?? false
            }
            return handled ? nil : event
        }
    }

    func stopRecording(controller: TilingController) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if recordingAction != nil {
            recordingAction = nil
            controller.suspendHotKeysForRecording(false)
        }
    }

    private func handleRecordedKey(
        keyCode: UInt32,
        rawFlags: UInt64,
        controller: TilingController
    ) -> Bool {
        guard let action = recordingAction else { return false }
        let mods = ShortcutCombo.carbonModifiers(fromCGEventFlags: rawFlags)

        if keyCode == 53 && mods == 0 {
            recorderHint = nil
            stopRecording(controller: controller)
            return true
        }

        if (keyCode == 51 || keyCode == 117) && mods == 0 {
            controller.setShortcut(nil, for: action)
            recorderHint = "已清空「\(action.title)」的快捷键"
            stopRecording(controller: controller)
            return true
        }

        let combo = ShortcutCombo(keyCode: keyCode, modifiers: mods)
        guard combo.hasModifier || combo.isFunctionKey else {
            recorderHint = "请至少搭配 ⌃ / ⌥ / ⇧ / ⌘ 中的一个修饰键（或使用 F1–F12），按 Esc 取消"
            return true
        }

        controller.setShortcut(combo, for: action)
        recorderHint = nil
        stopRecording(controller: controller)
        return true
    }
}

struct SettingsView: View {
    let controller: TilingController
    let viewModel: SettingsViewModel

    init(controller: TilingController, viewModel: SettingsViewModel = SettingsViewModel()) {
        self.controller = controller
        self.viewModel = viewModel
    }

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("常规与布局", systemImage: "square.grid.2x2")
                }

            displaysTab
                .tabItem {
                    Label("多屏配置", systemImage: "display.2")
                }

            borderTab
                .tabItem {
                    Label("边框外观", systemImage: "square.dashed")
                }

            floatRulesTab
                .tabItem {
                    Label("浮动规则", systemImage: "macwindow.on.rectangle")
                }

            hotKeysTab
                .tabItem {
                    Label("快捷键", systemImage: "keyboard")
                }
        }
        .padding(20)
        .frame(width: 600, height: 550)
        .onAppear {
            viewModel.refresh(controller: controller)
        }
        .onDisappear {
            viewModel.stopRecording(controller: controller)
        }
    }

    private var displaysTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("每块显示器可单独开启/暂停平铺，并独立保存布局预设、窗格上限与分栏比例。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(controller.displays) { display in
                    let isEnabled = controller.isDisplayEnabled(display.id)
                    let mode = controller.layoutMode(for: display.id)
                    let maxTiles = controller.maxTiles(for: display.id)
                    let range = controller.supportedTileRange(for: display.id)
                    let sideRatio = controller.preferences.splitWeights(for: display.id).sideMainRatio

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            MiniLayoutThumbnail(
                                mode: mode,
                                tileCount: maxTiles,
                                bounds: display.visibleFrame,
                                sideMainRatio: sideRatio,
                                isSelected: false
                            )

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(display.name)
                                        .font(.headline)
                                    Text(display.shortBadge)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(Int(display.frame.width))×\(Int(display.frame.height)) · \(controller.presetDescription(for: display.id))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Toggle("启用平铺", isOn: binding(
                                get: { isEnabled },
                                set: { controller.setDisplayEnabled($0, for: display.id) }
                            ))
                            .toggleStyle(.switch)
                        }

                        HStack(spacing: 12) {
                            Picker("布局", selection: binding(
                                get: { mode },
                                set: { controller.setLayoutMode($0, for: display.id) }
                            )) {
                                ForEach(LayoutMode.allCases) { item in
                                    Text(item.displayName).tag(item)
                                }
                            }
                            .frame(width: 170)

                            if mode == .free {
                                Text("自由手动调整")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Picker("窗格上限", selection: binding(
                                    get: { maxTiles },
                                    set: { controller.setMaxTiles($0, for: display.id) }
                                )) {
                                    ForEach(Array(range), id: \.self) { count in
                                        Text("\(count) 窗").tag(count)
                                    }
                                }
                                .frame(width: 150)
                            }

                            Spacer()

                            if mode != .free {
                                Button("重置比例") {
                                    controller.resetSplits(for: display.id)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var generalTab: some View {
        Form {
            if controller.isStageManagerEnabled {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("检测到 macOS「台前调度 (Stage Manager)」已开启")
                                .font(.callout.weight(.semibold))
                        }
                        Text("台前调度会自主管理屏幕侧边栏与窗口缩放，可能与 Lattice 平铺产生拉扯，建议关闭台前调度或暂停自动平铺。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Button(controller.preferences.preferences.isPaused ? "恢复平铺" : "暂时暂停平铺") {
                                controller.togglePause()
                            }
                            .controlSize(.small)
                            Button("打开桌面与程序坞设置…") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Picker("新屏幕默认布局", selection: binding(
                get: { controller.preferences.preferences.defaultLayoutMode },
                set: {
                    controller.preferences.preferences.defaultLayoutMode = $0
                    controller.retileAll()
                }
            )) {
                ForEach(LayoutMode.allCases) { mode in
                    Text("\(mode.displayName) (\(mode.englishName))").tag(mode)
                }
            }

            Picker("默认窗格上限", selection: binding(
                get: { controller.preferences.preferences.tilingConfig.defaultMaxTiles },
                set: {
                    controller.preferences.preferences.tilingConfig.defaultMaxTiles = $0
                    controller.retileAll()
                }
            )) {
                ForEach(1...5, id: \.self) { count in
                    Text("\(count) 个窗格").tag(count)
                }
            }

            Picker("屏幕已满时", selection: binding(
                get: { controller.preferences.preferences.tilingConfig.fullScreenBehavior },
                set: {
                    controller.preferences.preferences.tilingConfig.fullScreenBehavior = $0
                    controller.retileAll()
                }
            )) {
                ForEach(FullScreenBehavior.allCases) { behavior in
                    Text(behavior.displayName).tag(behavior)
                }
            }

            Picker("新窗口位置", selection: binding(
                get: { controller.preferences.preferences.tilingConfig.newWindowPlacement },
                set: {
                    controller.preferences.preferences.tilingConfig.newWindowPlacement = $0
                }
            )) {
                ForEach(NewWindowPlacement.allCases) { placement in
                    Text(placement.displayName).tag(placement)
                }
            }

            HStack {
                Text("屏幕外边距")
                Slider(
                    value: binding(
                        get: { controller.preferences.preferences.tilingConfig.outerPadding },
                        set: {
                            controller.preferences.preferences.tilingConfig.outerPadding = $0.rounded()
                            controller.retileAll()
                        }
                    ),
                    in: 0...32,
                    step: 2
                )
                Text("\(Int(controller.preferences.preferences.tilingConfig.outerPadding)) px")
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }

            HStack {
                Text("窗口间隙")
                Slider(
                    value: binding(
                        get: { controller.preferences.preferences.tilingConfig.windowGap },
                        set: {
                            controller.preferences.preferences.tilingConfig.windowGap = $0.rounded()
                            controller.retileAll()
                        }
                    ),
                    in: 0...28,
                    step: 2
                )
                Text("\(Int(controller.preferences.preferences.tilingConfig.windowGap)) px")
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }

            HStack {
                Text("侧栏主区默认比例")
                Slider(
                    value: binding(
                        get: { controller.preferences.preferences.tilingConfig.sideMainRatio },
                        set: {
                            controller.preferences.preferences.tilingConfig.sideMainRatio = $0
                            controller.retileAll()
                        }
                    ),
                    in: 0.35...0.75,
                    step: 0.01
                )
                Text("\(Int((controller.preferences.preferences.tilingConfig.sideMainRatio * 100).rounded()))%")
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }

            Toggle("自动学习并尊重应用最小尺寸", isOn: binding(
                get: { controller.preferences.preferences.tilingConfig.respectMinimumSizes },
                set: {
                    controller.preferences.preferences.tilingConfig.respectMinimumSizes = $0
                    controller.retileAll()
                }
            ))

            HStack {
                Text("已学习应用数量：\(controller.preferences.minSizeCache.entries.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重置最小尺寸记录") {
                    controller.preferences.resetMinSizes()
                    controller.retileAll()
                }
            }

            Toggle("登录时自动启动 Lattice", isOn: Binding(
                get: { viewModel.launchAtLogin },
                set: { newValue in
                    if LaunchAtLogin.setEnabled(newValue) {
                        viewModel.launchAtLogin = newValue
                    } else {
                        viewModel.launchAtLogin = LaunchAtLogin.isEnabled
                    }
                }
            ))
        }
        .formStyle(.grouped)
    }

    private var borderTab: some View {
        Form {
            Toggle("显示焦点窗口高亮边框", isOn: binding(
                get: { controller.preferences.preferences.borderEnabled },
                set: { controller.setBorderEnabled($0) }
            ))

            Toggle("显示堆叠窗格顶部悬停条（Hover Bar）", isOn: binding(
                get: { controller.preferences.preferences.stackHoverBarEnabled },
                set: { controller.setStackHoverBarEnabled($0) }
            ))

            HStack {
                Text("边框粗细")
                Slider(
                    value: binding(
                        get: { controller.preferences.preferences.borderWidth },
                        set: {
                            controller.preferences.preferences.borderWidth = $0.rounded()
                            controller.refreshBorderAppearance()
                        }
                    ),
                    in: 1...8,
                    step: 1
                )
                Text("\(Int(controller.preferences.preferences.borderWidth)) px")
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }

            HStack {
                Text("圆角半径")
                Slider(
                    value: binding(
                        get: { controller.preferences.preferences.borderCornerRadius },
                        set: {
                            controller.preferences.preferences.borderCornerRadius = $0.rounded()
                            controller.refreshBorderAppearance()
                        }
                    ),
                    in: 0...20,
                    step: 1
                )
                Text("\(Int(controller.preferences.preferences.borderCornerRadius)) px")
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }

            HStack {
                Text("边框颜色")
                Spacer()
                ForEach(colorPresets, id: \.hex) { preset in
                    let isSelected = controller.preferences.preferences.borderColorHex.uppercased() == preset.hex
                    Button {
                        controller.preferences.preferences.borderColorHex = preset.hex
                        controller.refreshBorderAppearance()
                    } label: {
                        Circle()
                            .fill(preset.color)
                            .frame(width: 22, height: 22)
                            .overlay {
                                if isSelected {
                                    Circle()
                                        .strokeBorder(.white, lineWidth: 2)
                                }
                            }
                            .shadow(radius: isSelected ? 2 : 0)
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var floatRulesTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("匹配以下规则的窗口将保持自由浮动，不参与平铺。支持整应用浮动，或仅对标题包含指定关键词的窗口生效。")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("新增按标题关键词匹配的浮动规则")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Picker("应用", selection: binding(
                        get: { viewModel.selectedRuleBundleID },
                        set: { viewModel.selectedRuleBundleID = $0 }
                    )) {
                        ForEach(viewModel.runningApps, id: \.bundleID) { app in
                            Text(app.appName).tag(app.bundleID)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)

                    TextField("标题包含关键词（留空则浮动整个应用）", text: binding(
                        get: { viewModel.newRuleTitleKeyword },
                        set: { viewModel.newRuleTitleKeyword = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)

                    Button("添加规则") {
                        guard let app = viewModel.runningApps.first(where: { $0.bundleID == viewModel.selectedRuleBundleID })
                        else {
                            return
                        }
                        controller.preferences.addFloatRule(
                            bundleID: app.bundleID,
                            appName: app.appName,
                            titleContains: viewModel.newRuleTitleKeyword
                        )
                        viewModel.newRuleTitleKeyword = ""
                        controller.retileAll()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(viewModel.selectedRuleBundleID.isEmpty)
                }
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            List {
                Section("已添加的浮动规则") {
                    if controller.preferences.preferences.floatRules.isEmpty {
                        Text("暂无自定义浮动规则")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(controller.preferences.preferences.floatRules) { rule in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Toggle(isOn: binding(
                                        get: { rule.isEnabled },
                                        set: { _ in
                                            controller.preferences.toggleFloatRule(id: rule.id)
                                            controller.retileAll()
                                        }
                                    )) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(rule.appName)
                                                Text(
                                                    (rule.titleContains?.isEmpty ?? true)
                                                        ? "整个应用"
                                                        : "标题含「\(rule.titleContains ?? "")」"
                                                )
                                                .font(.caption2.weight(.medium))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(
                                                    ((rule.titleContains?.isEmpty ?? true) ? Color.secondary : Color.accentColor).opacity(0.16),
                                                    in: Capsule()
                                                )
                                                .foregroundStyle(
                                                    (rule.titleContains?.isEmpty ?? true) ? Color.secondary : Color.accentColor
                                                )
                                            }
                                            Text(rule.bundleID)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    Spacer()

                                    Button {
                                        if viewModel.editingRuleID == rule.id {
                                            viewModel.editingRuleID = nil
                                        } else {
                                            viewModel.editingRuleID = rule.id
                                            viewModel.editingRuleTitleKeyword = rule.titleContains ?? ""
                                        }
                                    } label: {
                                        Image(systemName: "pencil")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("编辑窗口标题关键词")

                                    Button(role: .destructive) {
                                        if viewModel.editingRuleID == rule.id {
                                            viewModel.editingRuleID = nil
                                        }
                                        controller.preferences.removeFloatRule(id: rule.id)
                                        controller.retileAll()
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.plain)
                                }

                                if viewModel.editingRuleID == rule.id {
                                    HStack(spacing: 6) {
                                        TextField("标题关键词（留空表示整个应用）", text: binding(
                                            get: { viewModel.editingRuleTitleKeyword },
                                            set: { viewModel.editingRuleTitleKeyword = $0 }
                                        ))
                                        .textFieldStyle(.roundedBorder)

                                        Button("保存") {
                                            controller.preferences.updateFloatRule(
                                                id: rule.id,
                                                titleContains: viewModel.editingRuleTitleKeyword
                                            )
                                            viewModel.editingRuleID = nil
                                            controller.retileAll()
                                        }
                                        .controlSize(.small)

                                        Button("取消") {
                                            viewModel.editingRuleID = nil
                                        }
                                        .controlSize(.small)
                                    }
                                    .padding(.leading, 22)
                                }
                            }
                        }
                    }
                }

                Section {
                    ForEach(viewModel.runningApps, id: \.bundleID) { app in
                        let wholeAppExists = controller.preferences.preferences.floatRules.contains {
                            $0.bundleID == app.bundleID && ($0.titleContains?.isEmpty ?? true)
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.appName)
                                Text(app.bundleID)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if wholeAppExists {
                                Text("已添加整个应用")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Button("浮动整个应用") {
                                    controller.preferences.addFloatRule(
                                        bundleID: app.bundleID,
                                        appName: app.appName
                                    )
                                    controller.retileAll()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("从运行中的应用快速添加")
                        Spacer()
                        Button("刷新列表") {
                            viewModel.runningApps = controller.runningRegularApps()
                        }
                        .font(.caption)
                        .buttonStyle(.link)
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private var hotKeysTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("启用全局快捷键", isOn: binding(
                    get: { controller.preferences.preferences.hotKeysEnabled },
                    set: { controller.setHotKeysEnabled($0) }
                ))

                Spacer()

                Button("重新检测冲突") {
                    controller.refreshShortcutConflicts()
                }
                .controlSize(.small)

                Button("全部恢复默认") {
                    viewModel.stopRecording(controller: controller)
                    controller.resetAllShortcuts()
                }
                .controlSize(.small)
            }

            Text("拖窗口直接移入目标框，按住 ⌘ 拖移则单窗交换；点击下方快捷键按钮可重新录制（按 ⌫ 清空，Esc 取消）。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !controller.shortcutConflicts.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("检测到 \(controller.shortcutConflicts.count) 项快捷键冲突或占用，请留意标橙条目并点击右侧按钮改键。")
                        .font(.caption)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if let hint = viewModel.recorderHint {
                Text(hint)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }

            List(HotKeyAction.allCases) { action in
                let isRecording = viewModel.recordingAction == action
                let combo = controller.shortcut(for: action)
                let conflict = controller.shortcutConflicts[action]
                let isCustom = controller.isShortcutCustomized(action)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title)
                        if let conflict {
                            Text(conflict.message)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }

                    Spacer()

                    if isCustom {
                        Button("重置") {
                            viewModel.stopRecording(controller: controller)
                            controller.resetShortcut(for: action)
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }

                    Button {
                        if isRecording {
                            viewModel.stopRecording(controller: controller)
                        } else {
                            viewModel.startRecording(action, controller: controller)
                        }
                    } label: {
                        Text(isRecording ? "按键录制中…" : (combo?.displayLabel ?? "未设置"))
                            .font(.system(.callout, design: .monospaced))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .frame(minWidth: 92)
                            .background(
                                isRecording
                                    ? Color.accentColor
                                    : (conflict != nil ? Color.orange.opacity(0.18) : Color.secondary.opacity(0.14)),
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .foregroundStyle(
                                isRecording
                                    ? Color.white
                                    : (combo == nil ? Color.secondary : Color.primary)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 2)
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private func binding<T>(
        get: @escaping @MainActor @Sendable () -> T,
        set: @escaping @MainActor @Sendable (T) -> Void
    ) -> Binding<T> {
        Binding(get: get, set: set)
    }

    private var colorPresets: [(name: String, hex: String, color: Color)] {
        [
            ("蓝色", "#3B82F6", Color(red: 0.23, green: 0.51, blue: 0.96)),
            ("靛蓝", "#6366F1", Color(red: 0.39, green: 0.40, blue: 0.95)),
            ("青色", "#06B6D4", Color(red: 0.02, green: 0.71, blue: 0.83)),
            ("绿色", "#10B981", Color(red: 0.06, green: 0.73, blue: 0.51)),
            ("橙色", "#F59E0B", Color(red: 0.96, green: 0.62, blue: 0.04)),
            ("紫色", "#8B5CF6", Color(red: 0.55, green: 0.36, blue: 0.96)),
        ]
    }
}
