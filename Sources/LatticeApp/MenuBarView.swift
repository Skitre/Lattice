import AppKit
import LatticeCore
import LatticeOrchestrator
import LatticeSystem
import Observation
import SwiftUI

@MainActor
@Observable
final class MenuBarViewModel {
    var selectedDisplayID: DisplayID?
    var isSavingSetup = false
    var newSetupName = ""
}

struct MenuBarView: View {
    let controller: TilingController
    let viewModel: MenuBarViewModel
    let onOpenSettings: () -> Void
    let onOpenOnboarding: () -> Void
    let onClosePopover: () -> Void
    let onToggleOverview: () -> Void

    private let layoutColumns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    init(
        controller: TilingController,
        viewModel: MenuBarViewModel = MenuBarViewModel(),
        onOpenSettings: @escaping () -> Void,
        onOpenOnboarding: @escaping () -> Void,
        onClosePopover: @escaping () -> Void,
        onToggleOverview: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.viewModel = viewModel
        self.onOpenSettings = onOpenSettings
        self.onOpenOnboarding = onOpenOnboarding
        self.onClosePopover = onClosePopover
        self.onToggleOverview = onToggleOverview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if !controller.permissionManager.isTrusted {
                permissionBanner
            }

            if controller.isStageManagerEnabled && !controller.stageManagerWarningDismissed {
                stageManagerBanner
            }

            if controller.displays.count > 1 {
                displaySelectorSection
            }

            if let display = targetDisplay {
                perDisplayHeader(for: display)
                layoutSection(for: display)
                tileLimitSection(for: display)
            }

            if controller.focusedStackWindows.count > 1 {
                Divider()
                stackSection
            }

            Divider()

            setupsSection

            Divider()

            actionsSection

            if !controller.lastOverflowWindowNames.isEmpty {
                overflowNotice
            }

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 326)
        .onAppear {
            viewModel.selectedDisplayID = controller.activeDisplayID
                ?? viewModel.selectedDisplayID
                ?? controller.displays.first?.id
        }
    }

    private var headerSection: some View {
        HStack {
            HStack(spacing: 6) {
                Text("Lattice")
                    .font(.headline)
                statusBadge
            }

            Spacer()

            Button {
                controller.togglePause()
            } label: {
                Label(
                    controller.preferences.preferences.isPaused ? "恢复" : "暂停",
                    systemImage: controller.preferences.preferences.isPaused ? "play.fill" : "pause.fill"
                )
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var statusBadge: some View {
        let (label, color): (String, Color) = {
            if !controller.permissionManager.isTrusted {
                return ("需授权", .orange)
            }
            if controller.preferences.preferences.isPaused {
                return ("已暂停", .secondary)
            }
            return ("运行中", .green)
        }()

        return Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("需要授予“辅助功能”权限才能调整窗口位置与大小。")
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Button("前往授权…") {
                onClosePopover()
                onOpenOnboarding()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var stageManagerBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
                Text("已开启系统「台前调度 (Stage Manager)」")
                    .font(.caption.weight(.semibold))
            }
            Text("可能与自动平铺发生冲突，建议暂停平铺或关闭台前调度。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                if !controller.preferences.preferences.isPaused {
                    Button("暂停平铺") {
                        controller.togglePause()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }

                Button("系统设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Spacer()

                Button("忽略") {
                    controller.stageManagerWarningDismissed = true
                }
                .buttonStyle(.plain)
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var displaySelectorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("选择要控制的屏幕（\(controller.displays.count) 块）")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: layoutColumns, spacing: 6) {
                ForEach(controller.displays) { display in
                    let isSelected = targetDisplay?.id == display.id
                    let isEnabled = controller.isDisplayEnabled(display.id)
                    let isActive = controller.activeDisplayID == display.id
                    let mode = controller.layoutMode(for: display.id)
                    let limit = controller.maxTiles(for: display.id)

                    Button {
                        viewModel.selectedDisplayID = display.id
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                if isActive {
                                    Circle()
                                        .fill(isSelected ? Color.white : Color.green)
                                        .frame(width: 6, height: 6)
                                }
                                Text(display.name)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text(display.shortBadge)
                                    .font(.caption2)
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                            }
                            Text(
                                !isEnabled
                                    ? (mode == .free ? "自由模式（手动）" : "此屏幕已暂停")
                                    : "\(mode.displayName) · 最多 \(limit) 窗"
                            )
                                .font(.caption2)
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isSelected ? Color.accentColor : Color.secondary.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if controller.canUnstackFocusedWindow {
                MenuRowButton(
                    title: "拆出当前窗口为独立窗格",
                    shortcut: nil,
                    systemImage: "rectangle.badge.plus"
                ) {
                    controller.unstackFocusedWindow()
                }
            }
        }
    }

    private func perDisplayHeader(for display: DisplayInfo) -> some View {
        let isEnabled = controller.isDisplayEnabled(display.id)
        let winCount = controller.windowCount(on: display.id)
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(display.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(display.shortBadge)
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                Text("\(Int(display.frame.width))×\(Int(display.frame.height)) · \(winCount) 个窗口")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                controller.toggleDisplayEnabled(display.id)
            } label: {
                Text(isEnabled ? "平铺中" : "已停用")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        (isEnabled ? Color.green : Color.secondary).opacity(0.16),
                        in: Capsule()
                    )
                    .foregroundStyle(isEnabled ? Color.green : Color.secondary)
            }
            .buttonStyle(.plain)
            .help("单独开启或暂停此屏幕的自动平铺")
        }
    }

    private func layoutSection(for display: DisplayInfo) -> some View {
        let currentMode = controller.layoutMode(for: display.id)
        let currentMax = controller.maxTiles(for: display.id)
        let sideRatio = controller.preferences.splitWeights(for: display.id).sideMainRatio
        let isDisplayEnabled = controller.isDisplayEnabled(display.id)
        let isFree = currentMode == .free

        return VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: layoutColumns, spacing: 8) {
                ForEach(LayoutMode.tilingCases) { mode in
                    let isSelected = currentMode == mode
                    Button {
                        controller.setLayoutMode(mode, for: display.id)
                    } label: {
                        HStack(spacing: 8) {
                            MiniLayoutThumbnail(
                                mode: mode,
                                tileCount: currentMax,
                                bounds: display.visibleFrame,
                                sideMainRatio: sideRatio,
                                isSelected: isSelected
                            )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(mode.displayName)
                                    .font(.callout.weight(.medium))
                                Text(shortcutHint(for: mode))
                                    .font(.caption2)
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.82) : Color.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .background(
                            isSelected ? Color.accentColor : Color.secondary.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .opacity(isDisplayEnabled ? 1.0 : 0.72)
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                controller.setLayoutMode(.free, for: display.id)
            } label: {
                HStack(spacing: 8) {
                    MiniLayoutThumbnail(
                        mode: .free,
                        tileCount: 2,
                        bounds: display.visibleFrame,
                        sideMainRatio: sideRatio,
                        isSelected: isFree
                    )
                    VStack(alignment: .leading, spacing: 1) {
                        Text("自由模式（手动）")
                            .font(.callout.weight(.medium))
                        Text("此屏幕不自动平铺，窗口完全自由拖动")
                            .font(.caption2)
                            .foregroundStyle(isFree ? Color.white.opacity(0.85) : Color.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(
                    isFree ? Color.accentColor : Color.secondary.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .foregroundStyle(isFree ? Color.white : Color.primary)
            }
            .buttonStyle(.plain)
        }
    }

    private func tileLimitSection(for display: DisplayInfo) -> some View {
        let currentMode = controller.layoutMode(for: display.id)
        let range = controller.supportedTileRange(for: display.id)
        let currentLimit = controller.maxTiles(for: display.id)

        return Group {
            if currentMode == .free {
                Text("当前预设：\(controller.presetDescription(for: display.id))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("窗格上限")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        Spacer()

                        HStack(spacing: 4) {
                            ForEach(Array(range), id: \.self) { count in
                                let isSelected = currentLimit == count
                                Button {
                                    controller.setMaxTiles(count, for: display.id)
                                } label: {
                                    Text("\(count)")
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                        .frame(width: 26, height: 22)
                                        .background(
                                            isSelected ? Color.accentColor : Color.secondary.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 6)
                                        )
                                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Text("当前预设：\(controller.presetDescription(for: display.id))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var stackSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("当前区块堆叠（\(controller.focusedStackWindows.count) 个窗口）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(controller.shortcut(for: .stackPrev)?.displayLabel ?? "⌃⌥[") / \(controller.shortcut(for: .stackNext)?.displayLabel ?? "⌃⌥]")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ForEach(controller.focusedStackWindows) { win in
                let isActive = win.id == controller.focusedWindow?.id
                Button {
                    controller.activateStackedWindow(win.id)
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isActive ? Color.accentColor : Color.secondary.opacity(0.35))
                            .frame(width: 6, height: 6)
                        Text(win.appName)
                            .font(.caption.weight(isActive ? .semibold : .regular))
                        if !win.title.isEmpty {
                            Text("· \(win.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        isActive ? Color.accentColor.opacity(0.10) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            MenuRowButton(
                title: "按框总览面板",
                shortcut: controller.shortcut(for: .toggleOverview)?.displayLabel,
                systemImage: "rectangle.3.group"
            ) {
                onToggleOverview()
            }

            MenuRowButton(
                title: "立即重排",
                shortcut: controller.shortcut(for: .retile)?.displayLabel,
                systemImage: "arrow.trianglehead.2.clockwise"
            ) {
                controller.retileAll(recenterFloats: true)
            }

            if let display = targetDisplay, controller.layoutMode(for: display.id) != .free {
                MenuRowButton(
                    title: "重置「\(display.name)」分栏比例",
                    shortcut: nil,
                    systemImage: "arrow.counterclockwise"
                ) {
                    controller.resetSplits(for: display.id)
                }
            }

            if controller.focusedWindow != nil {
                MenuRowButton(
                    title: controller.isFocusedWindowZoomed ? "还原专注铺满窗口" : "专注铺满当前窗口",
                    shortcut: controller.shortcut(for: .toggleZoom)?.displayLabel,
                    systemImage: controller.isFocusedWindowZoomed
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right"
                ) {
                    controller.toggleZoomFocused()
                }
            }

            if let appName = controller.focusedAppName {
                let isFloating = controller.isFocusedAppFloatingByRule
                MenuRowButton(
                    title: isFloating ? "取消浮动 \(appName)" : "始终浮动 \(appName)",
                    shortcut: nil,
                    systemImage: isFloating ? "rectangle.inset.filled" : "macwindow.on.rectangle"
                ) {
                    controller.toggleFloatFocusedApp()
                }
            }

            if controller.focusedWindow != nil {
                let isTemp = controller.isFocusedWindowTempFloating
                MenuRowButton(
                    title: isTemp ? "恢复平铺当前窗口" : "临时浮动当前窗口",
                    shortcut: controller.shortcut(for: .toggleFloatWindow)?.displayLabel,
                    systemImage: "pin"
                ) {
                    controller.toggleTempFloatFocusedWindow()
                }
            }
        }
    }

    private var overflowNotice: some View {
        let names = controller.lastOverflowWindowNames.joined(separator: "、")
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            Text("空间不足，以下窗口已保持自由排列：\(names)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private var footerSection: some View {
        HStack {
            Button("设置…") {
                onClosePopover()
                onOpenSettings()
            }
            .buttonStyle(.plain)
            .font(.callout)

            Spacer()

            Button("退出 Lattice") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private var setupsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("工作组合")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    viewModel.isSavingSetup.toggle()
                    if viewModel.isSavingSetup {
                        viewModel.newSetupName = ""
                    }
                } label: {
                    Label(viewModel.isSavingSetup ? "取消" : "保存当前", systemImage: viewModel.isSavingSetup ? "xmark" : "plus")
                        .font(.caption2.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if viewModel.isSavingSetup {
                HStack(spacing: 6) {
                    TextField("组合名称（留空自动命名）", text: Bindable(viewModel).newSetupName)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .onSubmit { saveCurrentSetupFromMenu() }

                    Button("保存") {
                        saveCurrentSetupFromMenu()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if controller.setups.isEmpty && !viewModel.isSavingSetup {
                Text("暂无组合，可一键保存当前多屏布局与窗口槽位")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if !controller.setups.isEmpty {
                let rows = VStack(alignment: .leading, spacing: 2) {
                    ForEach(controller.setups) { setup in
                        let isActive = controller.lastAppliedSetupID == setup.id
                        Button {
                            controller.applySetup(id: setup.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: setup.iconName)
                                    .frame(width: 16)
                                    .foregroundStyle(isActive ? Color.accentColor : .secondary)
                                Text(setup.name)
                                    .font(.callout)
                                    .lineLimit(1)
                                if isActive {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 6, height: 6)
                                }
                                Spacer()
                                if let shortcut = setup.shortcut {
                                    Text(shortcut.displayLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                isActive ? Color.accentColor.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if controller.setups.count > 4 {
                    ScrollView {
                        rows
                    }
                    .frame(maxHeight: 132)
                } else {
                    rows
                }
            }

            if let message = controller.setupStatusMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func saveCurrentSetupFromMenu() {
        _ = controller.captureCurrentSetup(name: viewModel.newSetupName)
        viewModel.newSetupName = ""
        viewModel.isSavingSetup = false
    }

    private func shortcutHint(for mode: LayoutMode) -> String {
        switch mode {
        case .grid: controller.shortcut(for: .layoutGrid)?.displayLabel ?? mode.shortcutHint
        case .columns: controller.shortcut(for: .layoutColumns)?.displayLabel ?? mode.shortcutHint
        case .rows: controller.shortcut(for: .layoutRows)?.displayLabel ?? mode.shortcutHint
        case .side: controller.shortcut(for: .layoutSide)?.displayLabel ?? mode.shortcutHint
        case .free: mode.shortcutHint
        }
    }

    private var targetDisplay: DisplayInfo? {
        if let selected = viewModel.selectedDisplayID,
           let match = controller.displays.first(where: { $0.id == selected })
        {
            return match
        }
        if let activeID = controller.activeDisplayID,
           let match = controller.displays.first(where: { $0.id == activeID })
        {
            return match
        }
        return controller.displays.first
    }
}

private struct MenuRowButton: View {
    let title: String
    let shortcut: String?
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .frame(width: 16)
                    .foregroundStyle(.secondary)
                Text(title)
                    .lineLimit(1)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
