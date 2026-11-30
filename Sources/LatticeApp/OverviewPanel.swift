import AppKit
import LatticeCore
import LatticeOrchestrator
import LatticeSystem
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class OverviewViewModel {
    var snapshot: OverviewSnapshot?
    var accentColorHex: String = "#3B82F6"
    var selectedDisplayFilter: DisplayID?
    var hoveredDropTargetKey: String?
    var selectedWindowID: WindowID?

    func orderedVisibleWindows() -> [OverviewWindowItem] {
        guard let snapshot else { return [] }
        let sections = snapshot.displays.filter { section in
            selectedDisplayFilter == nil || section.id == selectedDisplayFilter
        }
        return sections.flatMap { section in
            section.tiles.flatMap(\.windows) + section.floatingWindows
        }
    }
}

private final class OverviewOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Hosts the full-screen Per-Display x Per-Tile Overview modal with keyboard & drag-and-drop support.
@MainActor
final class OverviewPanelController: NSObject, NSWindowDelegate {
    var onRequestClose: (@MainActor () -> Void)?

    private let controller: TilingController
    private let viewModel = OverviewViewModel()
    private let panel: OverviewOverlayPanel
    private var keyMonitor: Any?
    private var isShowing = false

    init(controller: TilingController) {
        self.controller = controller

        let initialRect = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = OverviewOverlayPanel(
            contentRect: initialRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [
            .transient,
            .moveToActiveSpace,
            .fullScreenAuxiliary,
        ]
        self.panel = panel
        super.init()

        panel.delegate = self
        panel.contentViewController = NSHostingController(
            rootView: OverviewPanelView(
                controller: controller,
                viewModel: viewModel,
                onDismiss: { [weak self] in
                    self?.onRequestClose?()
                }
            )
        )
    }

    func update(visible: Bool, snapshot: OverviewSnapshot?, accentColorHex: String) {
        viewModel.snapshot = snapshot
        viewModel.accentColorHex = accentColorHex

        guard visible, let snapshot else {
            hidePanel()
            return
        }

        if let filter = viewModel.selectedDisplayFilter,
           !snapshot.displays.contains(where: { $0.id == filter })
        {
            viewModel.selectedDisplayFilter = nil
        }

        if viewModel.selectedWindowID == nil ||
            !viewModel.orderedVisibleWindows().contains(where: { $0.id == viewModel.selectedWindowID })
        {
            viewModel.selectedWindowID = snapshot.focusedWindowID
                ?? viewModel.orderedVisibleWindows().first?.id
        }

        let targetScreen = resolveHostScreen(snapshot: snapshot)
        if let targetScreen {
            panel.setFrame(targetScreen.frame, display: true)
        }

        if !isShowing {
            isShowing = true
            NSApplication.shared.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            installKeyMonitor()
        } else {
            panel.orderFront(nil)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if isShowing {
            onRequestClose?()
        }
    }

    private func hidePanel() {
        guard isShowing else { return }
        isShowing = false
        viewModel.hoveredDropTargetKey = nil
        removeKeyMonitor()
        panel.orderOut(nil)
    }

    private func resolveHostScreen(snapshot: OverviewSnapshot) -> NSScreen? {
        let activeID = snapshot.activeDisplayID
        if let activeID,
           let matched = NSScreen.screens.first(where: { screen in
               let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
               return id == activeID
           })
        {
            return matched
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.isShowing else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // Esc
            onRequestClose?()
            return true
        case 36, 76: // Return / Enter
            let windows = viewModel.orderedVisibleWindows()
            if let selectedID = viewModel.selectedWindowID,
               let target = windows.first(where: { $0.id == selectedID })
            {
                controller.activateWindow(target.id, on: target.displayID, closeOverviewIfOpen: true)
            } else {
                onRequestClose?()
            }
            return true
        case 123, 126: // Left / Up
            moveSelection(delta: -1)
            return true
        case 124, 125: // Right / Down
            moveSelection(delta: 1)
            return true
        case 48: // Tab
            let back = event.modifierFlags.contains(.shift)
            moveSelection(delta: back ? -1 : 1)
            return true
        default:
            return false
        }
    }

    private func moveSelection(delta: Int) {
        let windows = viewModel.orderedVisibleWindows()
        guard !windows.isEmpty else { return }
        let currentIdx = windows.firstIndex(where: { $0.id == viewModel.selectedWindowID }) ?? 0
        let nextIdx = ((currentIdx + delta) % windows.count + windows.count) % windows.count
        viewModel.selectedWindowID = windows[nextIdx].id
    }
}

private struct OverviewPanelView: View {
    let controller: TilingController
    let viewModel: OverviewViewModel
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .onTapGesture {
                    onDismiss()
                }

            VStack(spacing: 14) {
                headerBar

                if let snapshot = viewModel.snapshot {
                    let visibleSections = snapshot.displays.filter {
                        viewModel.selectedDisplayFilter == nil || $0.id == viewModel.selectedDisplayFilter
                    }

                    if visibleSections.isEmpty {
                        emptyPlaceholder
                    } else {
                        ScrollView(.vertical) {
                            let useSideBySide = visibleSections.count > 1 && visibleSections.count <= 3
                            if useSideBySide {
                                HStack(alignment: .top, spacing: 14) {
                                    ForEach(visibleSections) { section in
                                        displaySectionCard(section)
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                            } else {
                                VStack(spacing: 14) {
                                    ForEach(visibleSections) { section in
                                        displaySectionCard(section)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 1360, maxHeight: 820)
            .background(
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color(nsColor: NSColor(calibratedWhite: 0.10, alpha: 0.92)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
            .padding(36)
        }
        .preferredColorScheme(.dark)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.3.group.fill")
                    .font(.title3)
                    .foregroundStyle(accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text("按框窗口总览")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("点击切窗 · 拖放移入任意框 · 按住 ⌘ 拖放单窗交换 · ←→↑↓ / ↩ / Esc")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.62))
                }
            }

            Spacer()

            if let snapshot = viewModel.snapshot, snapshot.displays.count > 1 {
                HStack(spacing: 6) {
                    filterChip(title: "全部屏幕", isSelected: viewModel.selectedDisplayFilter == nil) {
                        viewModel.selectedDisplayFilter = nil
                    }
                    ForEach(snapshot.displays) { section in
                        filterChip(
                            title: section.display.name,
                            isSelected: viewModel.selectedDisplayFilter == section.id
                        ) {
                            viewModel.selectedDisplayFilter = section.id
                        }
                    }
                }
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.white.opacity(0.65))
            }
            .buttonStyle(.plain)
            .help("关闭 (Esc)")
        }
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isSelected ? accentColor : Color.white.opacity(0.10),
                    in: Capsule()
                )
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("当前没有可展示的显示器窗口")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 260)
    }

    private func displaySectionCard(_ section: OverviewDisplaySection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if section.isActiveDisplay {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                }

                Text(section.display.name)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(section.display.shortBadge)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.12), in: Capsule())
                    .foregroundStyle(Color.white.opacity(0.8))

                Spacer()

                Text(
                    section.isEnabled
                        ? "\(section.layoutMode.displayName) · \(section.tiles.count)/\(section.maxTiles) 框"
                        : (section.layoutMode == .free ? "自由模式" : "已停用")
                )
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    (section.isEnabled ? accentColor : Color.white.opacity(0.3)).opacity(0.22),
                    in: Capsule()
                )
                .foregroundStyle(.white.opacity(0.9))
            }

            if section.isEnabled && section.layoutMode != .free {
                spatialTileCanvas(section)

                if section.tiles.count < section.maxTiles {
                    newTileDropStrip(for: section)
                }
            } else {
                freeDisplayDropCanvas(section)
            }

            if !section.floatingWindows.isEmpty {
                floatingStrip(section.floatingWindows)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    section.isActiveDisplay ? accentColor.opacity(0.55) : Color.white.opacity(0.10),
                    lineWidth: 1.2
                )
        )
    }

    private func spatialTileCanvas(_ section: OverviewDisplaySection) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.28))

                if section.tiles.isEmpty {
                    let dropKey = "empty-\(section.display.id)"
                    let isHovered = viewModel.hoveredDropTargetKey == dropKey
                    VStack(spacing: 6) {
                        Image(systemName: "square.dashed")
                            .font(.title2)
                            .foregroundStyle(isHovered ? accentColor : Color.white.opacity(0.38))
                        Text("暂无已平铺窗口，可从其他屏幕拖入此区域")
                            .font(.caption)
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(
                                isHovered ? accentColor : Color.white.opacity(0.12),
                                style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                            )
                    )
                    .onDrop(
                        of: [.plainText],
                        delegate: OverviewTileDropDelegate(
                            viewModel: viewModel,
                            controller: controller,
                            targetDisplayID: section.display.id,
                            targetSlot: nil,
                            dropKey: dropKey
                        )
                    )
                } else {
                    ForEach(section.tiles) { group in
                        let gap: CGFloat = 6
                        let boxW = max(90, CGFloat(group.normalizedRect.width) * w - gap)
                        let boxH = max(90, CGFloat(group.normalizedRect.height) * h - gap)
                        let originX = CGFloat(group.normalizedRect.x) * w + gap * 0.5
                        let originY = CGFloat(group.normalizedRect.y) * h + gap * 0.5

                        tileGroupBox(group, canUnstack: section.tiles.count < section.maxTiles)
                            .frame(width: boxW, height: boxH)
                            .offset(x: originX, y: originY)
                    }
                }
            }
        }
        .frame(minHeight: 330, maxHeight: 390)
    }

    private func tileGroupBox(_ group: OverviewTileGroup, canUnstack: Bool) -> some View {
        let isHovered = viewModel.hoveredDropTargetKey == group.id
        let isFocusedTile = group.windows.contains(where: \.isFocused)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("框 \(group.slotIndex + 1)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)

                if group.windows.count > 1 {
                    Text("堆叠 \(group.windows.count) 窗")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accentColor.opacity(0.32), in: Capsule())
                        .foregroundStyle(.white)
                }

                if group.isZoomed {
                    Text("专注铺满")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.28), in: Capsule())
                        .foregroundStyle(.orange)
                }

                Spacer()
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(group.windows) { win in
                        overviewWindowRow(win, canUnstack: canUnstack && group.windows.count > 1)
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(
                    isHovered
                        ? accentColor.opacity(0.24)
                        : Color(nsColor: NSColor(calibratedWhite: 0.16, alpha: 0.90))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isHovered
                        ? accentColor
                        : (isFocusedTile ? accentColor.opacity(0.65) : Color.white.opacity(0.14)),
                    lineWidth: isHovered ? 2.2 : 1.2
                )
        )
        .onDrop(
            of: [.plainText],
            delegate: OverviewTileDropDelegate(
                viewModel: viewModel,
                controller: controller,
                targetDisplayID: group.displayID,
                targetSlot: group.slotIndex,
                dropKey: group.id
            )
        )
    }

    private func overviewWindowRow(_ win: OverviewWindowItem, canUnstack: Bool) -> some View {
        let isSelected = viewModel.selectedWindowID == win.id

        return HStack(spacing: 8) {
            Image(nsImage: AppIconCache.shared.icon(pid: win.pid, bundleID: win.bundleID))
                .resizable()
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(win.appName)
                        .font(.callout.weight(win.isActiveInSlot ? .semibold : .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if win.isActiveInSlot && win.slotIndex >= 0 {
                        Text("前景")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(accentColor.opacity(0.35), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }

                if !win.title.isEmpty {
                    Text(win.title)
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.62))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if canUnstack {
                Button {
                    controller.unstackWindow(win.id, on: win.displayID, refreshOverview: true)
                } label: {
                    Image(systemName: "rectangle.badge.plus")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(5)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("拆出为独立窗格")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(
                    isSelected
                        ? accentColor.opacity(0.30)
                        : (win.isActiveInSlot ? Color.white.opacity(0.09) : Color.white.opacity(0.04))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    isSelected ? accentColor : Color.white.opacity(0.08),
                    lineWidth: isSelected ? 1.4 : 0.8
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            controller.activateWindow(win.id, on: win.displayID, closeOverviewIfOpen: true)
        }
        .onDrag {
            NSItemProvider(object: "\(win.displayID):\(win.id)" as NSString)
        }
    }

    private func newTileDropStrip(for section: OverviewDisplaySection) -> some View {
        let dropKey = "new-\(section.display.id)"
        let isHovered = viewModel.hoveredDropTargetKey == dropKey

        return HStack(spacing: 6) {
            Image(systemName: "plus.rectangle.on.rectangle")
                .font(.caption)
            Text("拖到此处作为新窗格放入「\(section.display.name)」")
                .font(.caption)
        }
        .foregroundStyle(isHovered ? .white : Color.white.opacity(0.65))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovered ? accentColor.opacity(0.28) : Color.black.opacity(0.18))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    isHovered ? accentColor : Color.white.opacity(0.18),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                )
        )
        .onDrop(
            of: [.plainText],
            delegate: OverviewTileDropDelegate(
                viewModel: viewModel,
                controller: controller,
                targetDisplayID: section.display.id,
                targetSlot: nil,
                dropKey: dropKey
            )
        )
    }

    private func freeDisplayDropCanvas(_ section: OverviewDisplaySection) -> some View {
        let dropKey = "free-\(section.display.id)"
        let isHovered = viewModel.hoveredDropTargetKey == dropKey

        return VStack(spacing: 6) {
            Image(systemName: "hand.draw")
                .font(.title3)
                .foregroundStyle(Color.white.opacity(0.5))
            Text(section.layoutMode == .free ? "该屏幕已设为自由模式，窗口按原始大小位置摆放" : "该屏幕已暂停自动平铺")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity, minHeight: 110)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isHovered ? accentColor.opacity(0.22) : Color.black.opacity(0.22))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isHovered ? accentColor : Color.white.opacity(0.10), lineWidth: 1)
        )
        .onDrop(
            of: [.plainText],
            delegate: OverviewTileDropDelegate(
                viewModel: viewModel,
                controller: controller,
                targetDisplayID: section.display.id,
                targetSlot: nil,
                dropKey: dropKey
            )
        )
    }

    private func floatingStrip(_ items: [OverviewWindowItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("未平铺 / 自由窗口（\(items.count)）")
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color.white.opacity(0.55))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(items) { win in
                        HStack(spacing: 6) {
                            Image(nsImage: AppIconCache.shared.icon(pid: win.pid, bundleID: win.bundleID))
                                .resizable()
                                .frame(width: 16, height: 16)
                            Text(win.title.isEmpty ? win.appName : "\(win.appName) · \(win.title)")
                                .font(.caption)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .frame(maxWidth: 160, alignment: .leading)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            controller.activateWindow(win.id, on: win.displayID, closeOverviewIfOpen: true)
                        }
                        .onDrag {
                            NSItemProvider(object: "\(win.displayID):\(win.id)" as NSString)
                        }
                    }
                }
            }
        }
    }

    private var accentColor: Color {
        let cleaned = viewModel.accentColorHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return .blue
        }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}

private struct OverviewTileDropDelegate: DropDelegate {
    let viewModel: OverviewViewModel
    let controller: TilingController
    let targetDisplayID: DisplayID
    let targetSlot: Int?
    let dropKey: String

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        let vm = viewModel
        let key = dropKey
        Task { @MainActor in
            vm.hoveredDropTargetKey = key
        }
    }

    func dropExited(info: DropInfo) {
        let vm = viewModel
        let key = dropKey
        Task { @MainActor in
            if vm.hoveredDropTargetKey == key {
                vm.hoveredDropTargetKey = nil
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let vm = viewModel
        let ctrl = controller
        let dstDisplay = targetDisplayID
        let dstSlot = targetSlot
        let swapRequested = NSEvent.modifierFlags.contains(.command)

        guard let provider = info.itemProviders(for: [.plainText]).first else {
            return false
        }

        _ = provider.loadObject(ofClass: NSString.self) { item, _ in
            guard let raw = item as? String else { return }
            let parts = raw.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  let fromDisplay = DisplayID(parts[0]),
                  let winID = WindowID(parts[1])
            else {
                return
            }

            Task { @MainActor in
                vm.hoveredDropTargetKey = nil
                ctrl.moveWindowBetweenTiles(
                    windowID: winID,
                    fromDisplay: fromDisplay,
                    toDisplay: dstDisplay,
                    targetSlot: dstSlot,
                    swap: swapRequested,
                    refreshOverview: true
                )
            }
        }

        return true
    }
}
