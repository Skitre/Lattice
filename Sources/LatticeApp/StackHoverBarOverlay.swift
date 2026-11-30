import AppKit
import Foundation
import LatticeCore
import LatticeOrchestrator
import LatticeSystem
import QuartzCore

private final class UnconstrainedHoverPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Manages per-stacked-tile interactive top pills that expand on hover and support click/unstack/card-drag.
@MainActor
public final class StackHoverBarController {
    public var onSelectWindow: (@MainActor (WindowID, DisplayID) -> Void)?
    public var onUnstackWindow: (@MainActor (WindowID, DisplayID) -> Void)?
    public var onBeginCardDrag: (@MainActor (WindowID, DisplayID, Int) -> Void)?
    public var onUpdateCardDrag: (@MainActor (Point, NSEvent.ModifierFlags) -> Void)?
    public var onFinishCardDrag: (@MainActor (Point, NSEvent.ModifierFlags) -> Void)?
    public var onCancelCardDrag: (@MainActor () -> Void)?

    private var entries: [String: HoverEntry] = [:]
    private let ghostPanel = CardDragGhostPanel()
    private var activeDraggingEntryID: String?

    @MainActor
    private final class HoverEntry {
        let panel: UnconstrainedHoverPanel
        let view: StackHoverBarView
        var item: StackedTileOverlayItem
        var isExpanded = false
        var collapseTask: Task<Void, Never>?

        init(panel: UnconstrainedHoverPanel, view: StackHoverBarView, item: StackedTileOverlayItem) {
            self.panel = panel
            self.view = view
            self.item = item
        }
    }

    public init() {}

    public func update(
        items: [StackedTileOverlayItem],
        visible: Bool,
        isDragging: Bool = false,
        accentColorHex: String
    ) {
        // Always tear down hover bars and drag ghost if hidden (e.g. pause, overview, screen lock),
        // even if a card drag was previously active.
        guard visible, !items.isEmpty else {
            hideAll()
            return
        }

        if activeDraggingEntryID != nil {
            if isDragging {
                // Keep existing panels untouched mid-card-drag.
                return
            }
            // The controller aborted the card drag externally while bars remain visible:
            // hide the floating ghost card and unwind view drag state before reconciling panels.
            ghostPanel.orderOut(nil)
            activeDraggingEntryID = nil
            for (_, entry) in entries {
                entry.collapseTask?.cancel()
                entry.collapseTask = nil
                entry.isExpanded = false
                entry.view.isExpanded = false
                entry.view.resetDragState()
            }
        }

        let accent = NSColor(hoverHex: accentColorHex) ?? .systemBlue
        let wantedIDs = Set(items.map(\.id))

        for id in Array(entries.keys) where !wantedIDs.contains(id) {
            if let removed = entries.removeValue(forKey: id) {
                removed.collapseTask?.cancel()
                removed.view.resetDragState()
                removed.panel.orderOut(nil)
            }
        }

        for item in items {
            let entry: HoverEntry
            if let existing = entries[item.id] {
                entry = existing
                entry.item = item
            } else {
                entry = makeEntry(for: item)
                entries[item.id] = entry
            }

            entry.view.item = item
            entry.view.accentColor = accent
            entry.view.isExpanded = entry.isExpanded

            let frame = panelFrame(for: item, expanded: entry.isExpanded)
            entry.panel.setFrame(frame, display: true)
            entry.panel.orderFrontRegardless()
            entry.view.needsDisplay = true
        }
    }

    public func hideAll() {
        ghostPanel.orderOut(nil)
        activeDraggingEntryID = nil
        for (_, entry) in entries {
            entry.collapseTask?.cancel()
            entry.isExpanded = false
            entry.view.resetDragState()
            entry.panel.orderOut(nil)
        }
        entries.removeAll()
    }

    private func makeEntry(for item: StackedTileOverlayItem) -> HoverEntry {
        let initialFrame = panelFrame(for: item, expanded: false)
        let view = StackHoverBarView(frame: NSRect(origin: .zero, size: initialFrame.size), item: item)

        let panel = UnconstrainedHoverPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [
            .transient,
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .ignoresCycle,
        ]
        panel.contentView = view

        let entry = HoverEntry(panel: panel, view: view, item: item)

        view.onHoverChanged = { [weak self, weak entry] hovered in
            guard let self, let entry else { return }
            if hovered {
                entry.collapseTask?.cancel()
                entry.collapseTask = nil
                self.setExpanded(true, for: entry)
            } else if self.activeDraggingEntryID != entry.item.id {
                self.scheduleCollapse(for: entry)
            }
        }

        view.onSelectWindow = { [weak self, weak entry] windowID in
            guard let self, let entry else { return }
            self.setExpanded(false, for: entry)
            self.onSelectWindow?(windowID, entry.item.displayID)
        }

        view.onUnstackWindow = { [weak self, weak entry] windowID in
            guard let self, let entry else { return }
            self.setExpanded(false, for: entry)
            self.onUnstackWindow?(windowID, entry.item.displayID)
        }

        view.onDragStarted = { [weak self, weak entry] windowItem, appKitLocation in
            guard let self, let entry else { return }
            self.activeDraggingEntryID = entry.item.id
            entry.collapseTask?.cancel()
            self.ghostPanel.show(window: windowItem, near: appKitLocation)
            self.onBeginCardDrag?(windowItem.id, entry.item.displayID, entry.item.slotIndex)
        }

        view.onDragMoved = { [weak self] appKitLocation, modifiers in
            guard let self else { return }
            self.ghostPanel.move(near: appKitLocation)
            self.onUpdateCardDrag?(Self.appKitPointToAX(appKitLocation), modifiers)
        }

        view.onDragEnded = { [weak self, weak entry] appKitLocation, modifiers in
            guard let self else { return }
            self.ghostPanel.orderOut(nil)
            self.activeDraggingEntryID = nil
            if let entry {
                self.setExpanded(false, for: entry)
            }
            self.onFinishCardDrag?(Self.appKitPointToAX(appKitLocation), modifiers)
        }

        view.onDragCancelled = { [weak self, weak entry] in
            guard let self else { return }
            self.ghostPanel.orderOut(nil)
            self.activeDraggingEntryID = nil
            if let entry {
                self.setExpanded(false, for: entry)
            }
            self.onCancelCardDrag?()
        }

        return entry
    }

    private func scheduleCollapse(for entry: HoverEntry) {
        entry.collapseTask?.cancel()
        entry.collapseTask = Task { @MainActor [weak self, weak entry] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled,
                  let self,
                  let entry,
                  self.activeDraggingEntryID != entry.item.id
            else {
                return
            }
            self.setExpanded(false, for: entry)
        }
    }

    private func setExpanded(_ expanded: Bool, for entry: HoverEntry) {
        guard entry.isExpanded != expanded else { return }
        entry.isExpanded = expanded
        entry.view.isExpanded = expanded
        let frame = panelFrame(for: entry.item, expanded: expanded)
        entry.panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.13
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            entry.panel.animator().setFrame(frame, display: true)
        }
        entry.view.needsDisplay = true
    }

    private func panelFrame(for item: StackedTileOverlayItem, expanded: Bool) -> NSRect {
        let count = max(1, item.windows.count)
        let pillWidth = max(100, min(210, CGFloat(count) * 26 + 44))
        let pillHeight: CGFloat = 20

        let screenBounds = NSScreen.screens
            .first(where: { $0.frame.intersects(NSRect(x: item.tileFrameAppKit.x, y: item.tileFrameAppKit.y, width: item.tileFrameAppKit.width, height: item.tileFrameAppKit.height)) })?
            .visibleFrame

        let tileMaxY = CGFloat(item.tileFrameAppKit.maxY)
        let maxTopY = screenBounds?.maxY ?? (tileMaxY + 12)
        let collapsedTopY = min(maxTopY, tileMaxY + 8)
        let centerX = CGFloat(item.tileFrameAppKit.midX)

        if !expanded {
            var originX = centerX - pillWidth * 0.5
            if let screenBounds {
                originX = max(screenBounds.minX + 6, min(screenBounds.maxX - pillWidth - 6, originX))
            }
            return NSRect(
                x: originX.rounded(),
                y: (collapsedTopY - pillHeight).rounded(),
                width: pillWidth.rounded(),
                height: pillHeight
            )
        }

        let cardWidth = max(pillWidth, min(286, max(230, CGFloat(item.tileFrameAppKit.width) - 16)))
        let headerHeight: CGFloat = 26
        let rowHeight: CGFloat = 38
        let bottomPadding: CGFloat = 6
        let cardHeight = headerHeight + CGFloat(count) * rowHeight + bottomPadding

        var originX = centerX - cardWidth * 0.5
        if let screenBounds {
            originX = max(screenBounds.minX + 6, min(screenBounds.maxX - cardWidth - 6, originX))
        }
        return NSRect(
            x: originX.rounded(),
            y: (collapsedTopY - cardHeight).rounded(),
            width: cardWidth.rounded(),
            height: cardHeight.rounded()
        )
    }

    private static func appKitPointToAX(_ appKitPoint: CGPoint) -> Point {
        let primaryHeight = DisplayGeometry.primaryDisplayHeight()
        return Point(
            x: Double(appKitPoint.x),
            y: primaryHeight > 0 ? (primaryHeight - Double(appKitPoint.y)) : Double(appKitPoint.y)
        )
    }
}

@MainActor
private final class StackHoverBarView: NSView {
    var item: StackedTileOverlayItem
    var accentColor: NSColor = .systemBlue
    var isExpanded = false {
        didSet {
            if !isExpanded {
                hoveredRowIndex = nil
                hoveredUnstackRowIndex = nil
            }
        }
    }

    var onHoverChanged: (@MainActor (Bool) -> Void)?
    var onSelectWindow: (@MainActor (WindowID) -> Void)?
    var onUnstackWindow: (@MainActor (WindowID) -> Void)?
    var onDragStarted: (@MainActor (OverviewWindowItem, CGPoint) -> Void)?
    var onDragMoved: (@MainActor (CGPoint, NSEvent.ModifierFlags) -> Void)?
    var onDragEnded: (@MainActor (CGPoint, NSEvent.ModifierFlags) -> Void)?
    var onDragCancelled: (@MainActor () -> Void)?

    private var trackingAreaRef: NSTrackingArea?
    private var hoveredRowIndex: Int?
    private var hoveredUnstackRowIndex: Int?

    private var pressedRowIndex: Int?
    private var pressedUnstack = false
    private var mouseDownAppKitLocation: CGPoint?
    private var didEnterCardDrag = false

    private let headerHeight: CGFloat = 26
    private let rowHeight: CGFloat = 38
    private let bottomPadding: CGFloat = 6

    init(frame: NSRect, item: StackedTileOverlayItem) {
        self.item = item
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool { false }

    func resetDragState() {
        pressedRowIndex = nil
        pressedUnstack = false
        mouseDownAppKitLocation = nil
        didEnterCardDrag = false
        hoveredRowIndex = nil
        hoveredUnstackRowIndex = nil
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        self.trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
        updateHoverHighlight(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        hoveredRowIndex = nil
        hoveredUnstackRowIndex = nil
        needsDisplay = true
        onHoverChanged?(false)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverHighlight(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard isExpanded else {
            onHoverChanged?(true)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        let (rowIdx, hitUnstack) = hitTestRow(at: local)
        pressedRowIndex = rowIdx
        pressedUnstack = hitUnstack
        mouseDownAppKitLocation = NSEvent.mouseLocation
        didEnterCardDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let rowIdx = pressedRowIndex,
              !pressedUnstack,
              item.windows.indices.contains(rowIdx),
              let downLoc = mouseDownAppKitLocation
        else {
            return
        }

        let currentLoc = NSEvent.mouseLocation
        let dist = hypot(currentLoc.x - downLoc.x, currentLoc.y - downLoc.y)

        if !didEnterCardDrag {
            guard dist > 6.0 else { return }
            didEnterCardDrag = true
            onDragStarted?(item.windows[rowIdx], currentLoc)
        } else {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            onDragMoved?(currentLoc, flags)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            pressedRowIndex = nil
            pressedUnstack = false
            mouseDownAppKitLocation = nil
            didEnterCardDrag = false
        }

        guard let rowIdx = pressedRowIndex, item.windows.indices.contains(rowIdx) else {
            if didEnterCardDrag {
                onDragCancelled?()
            }
            return
        }

        let win = item.windows[rowIdx]
        if didEnterCardDrag {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            onDragEnded?(NSEvent.mouseLocation, flags)
            return
        }

        let local = convert(event.locationInWindow, from: nil)
        let (upRow, upUnstack) = hitTestRow(at: local)
        if pressedUnstack && upUnstack && upRow == rowIdx {
            onUnstackWindow?(win.id)
        } else {
            onSelectWindow?(win.id)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.clear.setFill()
        dirtyRect.fill()

        if !isExpanded {
            drawCollapsedPill()
        } else {
            drawExpandedCard()
        }
    }

    private func drawCollapsedPill() {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height * 0.5, yRadius: rect.height * 0.5)
        NSColor(calibratedWhite: 0.10, alpha: 0.88).setFill()
        path.fill()

        let strokeColor = item.isFocusedTile
            ? accentColor.withAlphaComponent(0.95)
            : NSColor.white.withAlphaComponent(0.24)
        strokeColor.setStroke()
        path.lineWidth = 1.2
        path.stroke()

        let countText = "\(item.activeIndex + 1)/\(item.windows.count)" as NSString
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.92),
        ]
        let textSize = countText.size(withAttributes: textAttrs)

        let leftPadding: CGFloat = 10
        let rightPadding: CGFloat = 10
        let gap: CGFloat = 6
        let segmentsAreaWidth = max(24, rect.width - leftPadding - rightPadding - gap - textSize.width)
        let count = max(1, item.windows.count)
        let segGap: CGFloat = 3
        let segWidth = max(6, (segmentsAreaWidth - CGFloat(count - 1) * segGap) / CGFloat(count))
        let segHeight: CGFloat = 4
        let segY = rect.midY - segHeight * 0.5

        for idx in 0..<count {
            let segRect = NSRect(
                x: rect.minX + leftPadding + CGFloat(idx) * (segWidth + segGap),
                y: segY,
                width: segWidth,
                height: segHeight
            )
            let segPath = NSBezierPath(roundedRect: segRect, xRadius: 2, yRadius: 2)
            if idx == item.activeIndex {
                accentColor.setFill()
            } else {
                NSColor.white.withAlphaComponent(0.30).setFill()
            }
            segPath.fill()
        }

        let textRect = NSRect(
            x: rect.maxX - rightPadding - textSize.width,
            y: rect.midY - textSize.height * 0.5,
            width: textSize.width,
            height: textSize.height
        )
        countText.draw(in: textRect, withAttributes: textAttrs)
    }

    private func drawExpandedCard() {
        let cardRect = bounds.insetBy(dx: 1, dy: 1)
        let bgPath = NSBezierPath(roundedRect: cardRect, xRadius: 12, yRadius: 12)
        NSColor(calibratedWhite: 0.11, alpha: 0.94).setFill()
        bgPath.fill()

        NSColor.white.withAlphaComponent(0.18).setStroke()
        bgPath.lineWidth = 1.0
        bgPath.stroke()

        // Header
        let headerRect = NSRect(
            x: cardRect.minX + 10,
            y: cardRect.maxY - headerHeight,
            width: cardRect.width - 20,
            height: headerHeight
        )
        let headerStr = "堆叠 \(item.windows.count) 窗 · 拖卡片跨框重组" as NSString
        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.65),
        ]
        let headerSize = headerStr.size(withAttributes: headerAttrs)
        headerStr.draw(
            in: NSRect(
                x: headerRect.minX,
                y: headerRect.midY - headerSize.height * 0.5 - 1,
                width: headerRect.width,
                height: headerSize.height
            ),
            withAttributes: headerAttrs
        )

        for (idx, win) in item.windows.enumerated() {
            let rowRect = rectForRow(idx)
            let rowPath = NSBezierPath(roundedRect: rowRect, xRadius: 8, yRadius: 8)
            if hoveredRowIndex == idx {
                NSColor.white.withAlphaComponent(0.14).setFill()
                rowPath.fill()
            } else if win.isActiveInSlot {
                accentColor.withAlphaComponent(0.22).setFill()
                rowPath.fill()
            }

            if win.isActiveInSlot {
                let indicatorRect = NSRect(x: rowRect.minX + 4, y: rowRect.midY - 9, width: 3, height: 18)
                let indicatorPath = NSBezierPath(roundedRect: indicatorRect, xRadius: 1.5, yRadius: 1.5)
                accentColor.setFill()
                indicatorPath.fill()
            }

            let icon = AppIconCache.shared.icon(pid: win.pid, bundleID: win.bundleID)
            let iconRect = NSRect(x: rowRect.minX + 12, y: rowRect.midY - 10, width: 20, height: 20)
            icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)

            let unstackWidth: CGFloat = item.canUnstack ? 26 : 0
            let textMinX = iconRect.maxX + 8
            let textWidth = max(40, rowRect.maxX - 8 - unstackWidth - textMinX)

            let titleStyle = NSMutableParagraphStyle()
            titleStyle.lineBreakMode = .byTruncatingTail

            let appAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: win.isActiveInSlot ? .semibold : .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.95),
                .paragraphStyle: titleStyle,
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.58),
                .paragraphStyle: titleStyle,
            ]

            let titleTop = win.title.isEmpty ? rowRect.midY - 8 : rowRect.maxY - 18
            (win.appName as NSString).draw(
                in: NSRect(x: textMinX, y: titleTop, width: textWidth, height: 15),
                withAttributes: appAttrs
            )

            if !win.title.isEmpty {
                (win.title as NSString).draw(
                    in: NSRect(x: textMinX, y: rowRect.minY + 4, width: textWidth, height: 13),
                    withAttributes: subAttrs
                )
            }

            if item.canUnstack, let uRect = unstackButtonRect(for: rowRect) {
                let btnPath = NSBezierPath(roundedRect: uRect, xRadius: 5, yRadius: 5)
                if hoveredUnstackRowIndex == idx {
                    NSColor.white.withAlphaComponent(0.22).setFill()
                    btnPath.fill()
                }
                if let symbol = NSImage(systemSymbolName: "rectangle.badge.plus", accessibilityDescription: "拆出")?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
                {
                    let tinted = tintSymbol(symbol, color: NSColor.white.withAlphaComponent(hoveredUnstackRowIndex == idx ? 0.95 : 0.72))
                    let symSize = tinted.size
                    let symRect = NSRect(
                        x: uRect.midX - symSize.width * 0.5,
                        y: uRect.midY - symSize.height * 0.5,
                        width: symSize.width,
                        height: symSize.height
                    )
                    tinted.draw(in: symRect)
                }
            }
        }
    }

    private func rectForRow(_ index: Int) -> NSRect {
        let cardRect = bounds.insetBy(dx: 1, dy: 1)
        let topY = cardRect.maxY - headerHeight - CGFloat(index) * rowHeight
        return NSRect(
            x: cardRect.minX + 6,
            y: topY - rowHeight + 2,
            width: cardRect.width - 12,
            height: rowHeight - 4
        )
    }

    private func unstackButtonRect(for rowRect: NSRect) -> NSRect? {
        guard item.canUnstack else { return nil }
        return NSRect(x: rowRect.maxX - 24, y: rowRect.midY - 11, width: 20, height: 22)
    }

    private func hitTestRow(at localPoint: CGPoint) -> (row: Int?, unstack: Bool) {
        guard isExpanded else { return (nil, false) }
        for idx in item.windows.indices {
            let r = rectForRow(idx)
            if r.contains(localPoint) {
                if let uRect = unstackButtonRect(for: r), uRect.contains(localPoint) {
                    return (idx, true)
                }
                return (idx, false)
            }
        }
        return (nil, false)
    }

    private func updateHoverHighlight(with event: NSEvent) {
        guard isExpanded else { return }
        let local = convert(event.locationInWindow, from: nil)
        let (row, unstack) = hitTestRow(at: local)
        let nextUnstack = unstack ? row : nil
        if hoveredRowIndex != row || hoveredUnstackRowIndex != nextUnstack {
            hoveredRowIndex = row
            hoveredUnstackRowIndex = nextUnstack
            needsDisplay = true
        }
    }

    private func tintSymbol(_ image: NSImage, color: NSColor) -> NSImage {
        let copy = image.copy() as? NSImage ?? image
        copy.lockFocus()
        color.set()
        NSRect(origin: .zero, size: copy.size).fill(using: .sourceAtop)
        copy.unlockFocus()
        return copy
    }
}

@MainActor
private final class CardDragGhostPanel: NSPanel {
    private let ghostView = CardDragGhostView(frame: NSRect(x: 0, y: 0, width: 210, height: 34))

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 210, height: 34),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 3)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.transient, .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = ghostView
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    func show(window: OverviewWindowItem, near appKitLocation: CGPoint) {
        ghostView.windowItem = window
        ghostView.needsDisplay = true
        move(near: appKitLocation)
        orderFrontRegardless()
    }

    func move(near appKitLocation: CGPoint) {
        setFrameOrigin(NSPoint(x: appKitLocation.x + 12, y: appKitLocation.y - 18))
    }
}

@MainActor
private final class CardDragGhostView: NSView {
    var windowItem: OverviewWindowItem?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.clear.setFill()
        dirtyRect.fill()

        guard let item = windowItem else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        NSColor(calibratedWhite: 0.14, alpha: 0.92).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.28).setStroke()
        path.lineWidth = 1
        path.stroke()

        let icon = AppIconCache.shared.icon(pid: item.pid, bundleID: item.bundleID)
        icon.draw(in: NSRect(x: 10, y: 7, width: 20, height: 20))

        let label = (item.title.isEmpty ? item.appName : "\(item.appName) · \(item.title)") as NSString
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: style,
        ]
        label.draw(in: NSRect(x: 36, y: 9, width: bounds.width - 44, height: 16), withAttributes: attrs)
    }
}

private extension NSColor {
    convenience init?(hoverHex hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 0.95)
    }
}
