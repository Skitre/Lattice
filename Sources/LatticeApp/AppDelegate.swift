import AppKit
import LatticeCore
import LatticeOrchestrator
import Observation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = TilingController()
    private let borderOverlay = BorderOverlayController()
    private let dropHighlightOverlay = DropHighlightOverlayController()
    private let stackHoverBarOverlay = StackHoverBarController()
    private let dividerOverlay = DividerOverlayController()
    private let menuBarViewModel = MenuBarViewModel()

    private var overviewPanelController: OverviewPanelController?
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupOverlays()
        setupStatusItem()
        setupPopover()
        observeControllerState()

        controller.start()

        if !controller.permissionManager.isTrusted {
            openOnboarding()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dividerOverlay.hideAll()
        stackHoverBarOverlay.hideAll()
        controller.stop()
    }

    private func setupOverlays() {
        dividerOverlay.onBeginDrag = { [weak self] divider, pointAX in
            self?.controller.beginDividerDrag(divider, at: pointAX)
        }
        dividerOverlay.onUpdateDrag = { [weak self] pointAX in
            self?.controller.updateDividerDrag(at: pointAX)
        }
        dividerOverlay.onFinishDrag = { [weak self] pointAX in
            self?.controller.finishDividerDrag(at: pointAX)
        }
        dividerOverlay.onCancelDrag = { [weak self] in
            self?.controller.cancelDividerDrag()
        }

        stackHoverBarOverlay.onSelectWindow = { [weak self] windowID, displayID in
            self?.controller.activateWindow(windowID, on: displayID)
        }
        stackHoverBarOverlay.onUnstackWindow = { [weak self] windowID, displayID in
            self?.controller.unstackWindow(windowID, on: displayID)
        }
        stackHoverBarOverlay.onBeginCardDrag = { [weak self] windowID, displayID, slotIdx in
            self?.controller.beginCardDrag(windowID: windowID, sourceDisplayID: displayID, sourceSlotIndex: slotIdx)
        }
        stackHoverBarOverlay.onUpdateCardDrag = { [weak self] pointAX, modifiers in
            self?.controller.updateCardDrag(at: pointAX, modifiers: modifiers)
        }
        stackHoverBarOverlay.onFinishCardDrag = { [weak self] pointAX, modifiers in
            self?.controller.finishCardDrag(at: pointAX, modifiers: modifiers)
        }
        stackHoverBarOverlay.onCancelCardDrag = { [weak self] in
            self?.controller.cancelCardDrag()
        }

        let overview = OverviewPanelController(controller: controller)
        overview.onRequestClose = { [weak self] in
            self?.controller.closeOverview()
        }
        self.overviewPanelController = overview
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "rectangle.split.2x2",
                accessibilityDescription: "Lattice"
            )
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        self.statusItem = item
    }

    private func setupPopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: MenuBarView(
                controller: controller,
                viewModel: menuBarViewModel,
                onOpenSettings: { [weak self] in self?.openSettings() },
                onOpenOnboarding: { [weak self] in self?.openOnboarding() },
                onClosePopover: { [weak self] in self?.popover.performClose(nil) },
                onToggleOverview: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.controller.toggleOverview()
                }
            )
        )
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            controller.refreshFocusAndBorder()
            let buttonScreenID = (button.window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value
            menuBarViewModel.selectedDisplayID = controller.activeDisplayID
                ?? buttonScreenID
                ?? controller.displays.first?.id
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func openSettings() {
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(controller: controller))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Lattice 设置"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        self.settingsWindow = window
    }

    private func openOnboarding() {
        if let onboardingWindow {
            onboardingWindow.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(
            rootView: OnboardingView(
                controller: controller,
                onClose: { [weak self] in
                    self?.onboardingWindow?.close()
                }
            )
        )
        let window = NSWindow(contentViewController: hosting)
        window.title = "Lattice 权限引导"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        self.onboardingWindow = window
    }

    private func observeControllerState() {
        withObservationTracking {
            let prefs = controller.preferences.preferences
            let rect = controller.borderTargetRect
            let stackBadge = controller.focusedStackBadge
            let stackedOverlays = controller.stackedTileOverlays
            let dividerOverlays = controller.dividerOverlays
            let isOverviewVisible = controller.isOverviewVisible
            let overviewSnapshot = controller.overviewSnapshot
            let dropHighlight = controller.dropHighlight
            let isDragging = controller.isDragging
            let isDividerDragging = controller.isDividerDragging
            let isCardDragging = controller.isCardDragging
            let isTrusted = controller.permissionManager.isTrusted
            let isPaused = prefs.isPaused

            borderOverlay.update(
                frame: rect,
                visible: prefs.borderEnabled && !isPaused && isTrusted && !isDragging && !isOverviewVisible,
                width: prefs.borderWidth,
                cornerRadius: prefs.borderCornerRadius,
                colorHex: prefs.borderColorHex,
                stackBadge: prefs.stackHoverBarEnabled ? nil : stackBadge
            )

            stackHoverBarOverlay.update(
                items: stackedOverlays,
                visible: prefs.stackHoverBarEnabled && !isPaused && isTrusted && !isDragging && !isOverviewVisible,
                isDragging: isCardDragging,
                accentColorHex: prefs.borderColorHex
            )

            dividerOverlay.update(
                items: dividerOverlays,
                visible: !isPaused && isTrusted && (!isDragging || isDividerDragging) && !isOverviewVisible,
                isDragging: isDividerDragging,
                accentColorHex: prefs.borderColorHex
            )

            overviewPanelController?.update(
                visible: isOverviewVisible,
                snapshot: overviewSnapshot,
                accentColorHex: prefs.borderColorHex
            )

            dropHighlightOverlay.update(dropHighlight)
            statusItem?.button?.appearsDisabled = isPaused || !isTrusted
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeControllerState()
            }
        }
    }
}
