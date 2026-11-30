import AppKit
import Foundation
import LatticeCore
import LatticeOrchestrator
import LatticeSystem

private final class UnconstrainedDividerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Manages invisible-until-hovered interactive divider grab handles placed in the internal gaps
/// between adjacent tiled windows for silky-smooth, lockstep live resizing.
@MainActor
public final class DividerOverlayController {
    public var onBeginDrag: (@MainActor (TileDivider, Point) -> Rect?)?
    public var onUpdateDrag: (@MainActor (Point) -> Rect?)?
    public var onFinishDrag: (@MainActor (Point) -> Void)?
    public var onCancelDrag: (@MainActor () -> Void)?

    private var entries: [String: DividerEntry] = [:]
    private var activeDraggingID: String?

    @MainActor
    private final class DividerEntry {
        let panel: UnconstrainedDividerPanel
        let view: DividerHandleView
        var item: DividerOverlayItem

        init(panel: UnconstrainedDividerPanel, view: DividerHandleView, item: DividerOverlayItem) {
            self.panel = panel
            self.view = view
            self.item = item
        }
    }

    public init() {}

    public func update(
        items: [DividerOverlayItem],
        visible: Bool,
        isDragging: Bool = false,
        accentColorHex: String
    ) {
        // Always tear down panels if hidden (e.g. pause, overview, screen lock, permission revoked),
        // even if a drag was previously active so no panel can ever freeze on screen.
        guard visible, !items.isEmpty else {
            hideAll()
            return
        }

        if activeDraggingID != nil {
            if isDragging {
                // Never disrupt the actively dragged divider panel mid-gesture.
                return
            }
            // The controller aborted the drag externally (e.g. layout/zoom hotkey mid-drag):
            // unwind view drag state and pushed resize cursor before reconciling panels.
            activeDraggingID = nil
            for (_, entry) in entries {
                entry.view.resetVisualState()
            }
        }

        let accent = NSColor(dividerHex: accentColorHex) ?? .systemBlue
        let wantedIDs = Set(items.map(\.id))

        for id in Array(entries.keys) where !wantedIDs.contains(id) {
            if let removed = entries.removeValue(forKey: id) {
                removed.view.resetVisualState()
                removed.panel.orderOut(nil)
            }
        }

        for item in items {
            let entry: DividerEntry
            let axisChanged: Bool
            if let existing = entries[item.id] {
                axisChanged = existing.item.divider.axis != item.divider.axis
                entry = existing
                entry.item = item
            } else {
                axisChanged = false
                entry = makeEntry(for: item)
                entries[item.id] = entry
            }

            entry.view.item = item
            entry.view.accentColor = accent

            let frame = Self.toNSRect(item.frameAppKit)
            let frameChanged = !entry.panel.frame.equalTo(frame)
            if frameChanged {
                entry.panel.setFrame(frame, display: true)
            }
            if axisChanged || frameChanged {
                entry.panel.invalidateCursorRects(for: entry.view)
            }
            entry.panel.orderFrontRegardless()
            entry.view.needsDisplay = true
        }
    }

    public func hideAll() {
        activeDraggingID = nil
        for (_, entry) in entries {
            entry.view.resetVisualState()
            entry.panel.orderOut(nil)
        }
        entries.removeAll()
    }

    private func makeEntry(for item: DividerOverlayItem) -> DividerEntry {
        let initialFrame = Self.toNSRect(item.frameAppKit)
        let view = DividerHandleView(
            frame: NSRect(origin: .zero, size: initialFrame.size),
            item: item
        )

        let panel = UnconstrainedDividerPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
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

        let entry = DividerEntry(panel: panel, view: view, item: item)

        view.onDragBegan = { [weak self, weak entry] pointAX in
            guard let self, let entry else { return false }
            guard let rect = self.onBeginDrag?(entry.item.divider, pointAX) else {
                return false
            }
            self.activeDraggingID = entry.item.id
            // Hide other non-dragged dividers while this divider is moving.
            for (id, other) in self.entries where id != entry.item.id {
                other.view.resetVisualState()
                other.panel.orderOut(nil)
            }
            Self.movePanelFast(entry.panel, to: Self.toNSRect(rect))
            entry.panel.orderFrontRegardless()
            return true
        }

        view.onDragMoved = { [weak self, weak entry] pointAX in
            guard let self, let entry else { return false }
            guard let rect = self.onUpdateDrag?(pointAX) else {
                // Controller already aborted the drag synchronously (e.g. hotkey fired before next tick):
                // immediately unwind drag/cursor state without waiting for the next overlay update.
                self.activeDraggingID = nil
                entry.view.resetVisualState()
                return false
            }
            Self.movePanelFast(entry.panel, to: Self.toNSRect(rect))
            return true
        }

        view.onDragEnded = { [weak self] pointAX in
            guard let self else { return }
            self.activeDraggingID = nil
            self.onFinishDrag?(pointAX)
        }

        view.onDragCancelled = { [weak self] in
            guard let self else { return }
            self.activeDraggingID = nil
            self.onCancelDrag?()
        }

        return entry
    }

    /// Moves the panel via zero-redraw `setFrameOrigin` when size is unchanged (120Hz drag path).
    private static func movePanelFast(_ panel: NSPanel, to nsRect: NSRect) {
        let current = panel.frame
        if abs(current.width - nsRect.width) <= 0.5 && abs(current.height - nsRect.height) <= 0.5 {
            if abs(current.origin.x - nsRect.origin.x) > 0.25 || abs(current.origin.y - nsRect.origin.y) > 0.25 {
                panel.setFrameOrigin(nsRect.origin)
            }
        } else {
            panel.setFrame(nsRect, display: false)
        }
    }

    private static func toNSRect(_ rect: Rect) -> NSRect {
        NSRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }
}

@MainActor
private final class DividerHandleView: NSView {
    /// Near-zero non-zero alpha (~3/255) so macOS WindowServer always hit-tests the entire divider
    /// strip instead of passing clicks through `alpha == 0` pixels, while staying visually invisible.
    private static let hitTestInvisibleFill = NSColor(calibratedWhite: 0.0, alpha: 0.01)

    var item: DividerOverlayItem
    var accentColor: NSColor = .systemBlue

    var onDragBegan: (@MainActor (Point) -> Bool)?
    var onDragMoved: (@MainActor (Point) -> Bool)?
    var onDragEnded: (@MainActor (Point) -> Void)?
    var onDragCancelled: (@MainActor () -> Void)?

    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isDragging = false
    private var didPushDragCursor = false

    init(frame: NSRect, item: DividerOverlayItem) {
        self.item = item
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// As an `LSUIElement` non-activating floating panel, accept the very first click immediately
    /// instead of letting AppKit swallow it while Lattice is inactive.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool { false }

    func resetVisualState() {
        popDragCursorIfNeeded()
        isHovered = false
        isDragging = false
        needsDisplay = true
    }

    private var resizeCursor: NSCursor {
        item.divider.axis == .vertical ? .resizeLeftRight : .resizeUpDown
    }

    private func pushDragCursor() {
        if !didPushDragCursor {
            resizeCursor.push()
            didPushDragCursor = true
        }
        resizeCursor.set()
    }

    private func popDragCursorIfNeeded() {
        if didPushDragCursor {
            NSCursor.pop()
            didPushDragCursor = false
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: resizeCursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        self.trackingAreaRef = area
    }

    override func cursorUpdate(with event: NSEvent) {
        resizeCursor.set()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        resizeCursor.set()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if !isDragging {
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let accepted = onDragBegan?(Self.currentMouseAX()) ?? false
        guard accepted else { return }
        isDragging = true
        pushDragCursor()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let accepted = onDragMoved?(Self.currentMouseAX()) ?? false
        if accepted && isDragging {
            resizeCursor.set()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        popDragCursorIfNeeded()
        isHovered = isPointerCurrentlyInsideBounds()
        needsDisplay = true
        onDragEnded?(Self.currentMouseAX())
    }

    override func rightMouseDown(with event: NSEvent) {
        if isDragging {
            isDragging = false
            popDragCursorIfNeeded()
            isHovered = isPointerCurrentlyInsideBounds()
            needsDisplay = true
            onDragCancelled?()
            return
        }
        super.rightMouseDown(with: event)
    }

    private func isPointerCurrentlyInsideBounds() -> Bool {
        guard let window else { return false }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let inView = convert(inWindow, from: nil)
        return bounds.contains(inView)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Self.hitTestInvisibleFill.setFill()
        dirtyRect.fill()

        guard isHovered || isDragging else { return }

        let isVertical = item.divider.axis == .vertical

        if isDragging {
            // Subtle full-span accent guideline while actively dragging.
            let lineRect: NSRect
            if isVertical {
                lineRect = NSRect(
                    x: (bounds.midX - 1.0).rounded(),
                    y: 4,
                    width: 2.0,
                    height: max(8, bounds.height - 8)
                )
            } else {
                lineRect = NSRect(
                    x: 4,
                    y: (bounds.midY - 1.0).rounded(),
                    width: max(8, bounds.width - 8),
                    height: 2.0
                )
            }
            let linePath = NSBezierPath(roundedRect: lineRect, xRadius: 1, yRadius: 1)
            accentColor.withAlphaComponent(0.45).setFill()
            linePath.fill()
        }

        // Centered tactile grab pill (macOS Split View / Stage Manager aesthetic).
        let pillThickness: CGFloat = isDragging ? 4.5 : 4.0
        let maxPillSpan: CGFloat = isDragging ? 56.0 : 44.0
        let pillRect: NSRect
        if isVertical {
            let span = min(maxPillSpan, max(16, bounds.height - 12))
            pillRect = NSRect(
                x: bounds.midX - pillThickness * 0.5,
                y: bounds.midY - span * 0.5,
                width: pillThickness,
                height: span
            )
        } else {
            let span = min(maxPillSpan, max(16, bounds.width - 12))
            pillRect = NSRect(
                x: bounds.midX - span * 0.5,
                y: bounds.midY - pillThickness * 0.5,
                width: span,
                height: pillThickness
            )
        }

        let haloRect = pillRect.insetBy(dx: -1.0, dy: -1.0)
        let haloPath = NSBezierPath(
            roundedRect: haloRect,
            xRadius: haloRect.width * 0.5,
            yRadius: haloRect.height * 0.5
        )
        NSColor.black.withAlphaComponent(isDragging ? 0.30 : 0.24).setFill()
        haloPath.fill()

        let pillPath = NSBezierPath(
            roundedRect: pillRect,
            xRadius: pillThickness * 0.5,
            yRadius: pillThickness * 0.5
        )
        let fillColor = isDragging
            ? accentColor.withAlphaComponent(0.95)
            : NSColor.white.withAlphaComponent(0.86)
        fillColor.setFill()
        pillPath.fill()
    }

    private static func currentMouseAX() -> Point {
        let appKitPoint = NSEvent.mouseLocation
        let primaryHeight = DisplayGeometry.primaryDisplayHeight()
        return Point(
            x: Double(appKitPoint.x),
            y: primaryHeight > 0 ? (primaryHeight - Double(appKitPoint.y)) : Double(appKitPoint.y)
        )
    }
}

private extension NSColor {
    convenience init?(dividerHex hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 0.95)
    }
}
