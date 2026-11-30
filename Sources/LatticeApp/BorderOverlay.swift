import AppKit
import Foundation
import LatticeCore
import QuartzCore

private final class UnconstrainedOverlayPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Renders a mouse-passthrough, non-activating rounded highlight border around the focused tiled window,
/// including a subtle top stack indicator pill when multiple windows share the tile.
@MainActor
public final class BorderOverlayController {
    private let panel: NSPanel
    private let strokeView: BorderStrokeView
    private var isShown = false
    private var lastTargetRect: NSRect?

    public init() {
        let initialFrame = NSRect(x: 0, y: 0, width: 100, height: 100)
        self.strokeView = BorderStrokeView(frame: initialFrame)

        let panel = UnconstrainedOverlayPanel(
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
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [
            .transient,
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .ignoresCycle,
        ]
        panel.contentView = strokeView
        self.panel = panel
    }

    public func update(
        frame: Rect?,
        visible: Bool,
        width: Double,
        cornerRadius: Double,
        colorHex: String,
        stackBadge: TileStackBadge? = nil
    ) {
        guard visible, let frame, frame.width > 10, frame.height > 10 else {
            isShown = false
            lastTargetRect = nil
            panel.orderOut(nil)
            return
        }

        let clampedWidth = max(1.0, min(12.0, width))
        let expand = clampedWidth + 2.0
        let hasStack = (stackBadge?.totalCount ?? 0) > 1
        let topExtra = hasStack ? 10.0 : 0.0

        let panelRect = NSRect(
            x: frame.x - expand,
            y: frame.y - expand,
            width: frame.width + expand * 2,
            height: frame.height + expand * 2 + topExtra
        )

        strokeView.borderWidth = CGFloat(clampedWidth)
        strokeView.cornerRadius = CGFloat(max(0, cornerRadius))
        strokeView.borderColor = NSColor(latticeHex: colorHex) ?? .systemBlue
        strokeView.insetPadding = CGFloat(expand)
        strokeView.topExtra = CGFloat(topExtra)
        strokeView.stackBadge = hasStack ? stackBadge : nil
        strokeView.needsDisplay = true

        if !isShown {
            isShown = true
            lastTargetRect = panelRect
            panel.setFrame(panelRect, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            let maxDelta: CGFloat = {
                guard let prev = lastTargetRect else { return .greatestFiniteMagnitude }
                return max(
                    abs(prev.minX - panelRect.minX),
                    abs(prev.minY - panelRect.minY),
                    abs(prev.width - panelRect.width),
                    abs(prev.height - panelRect.height)
                )
            }()
            let previousRect = lastTargetRect
            lastTargetRect = panelRect
            if let previousRect, !Self.isSameScreen(previousRect, panelRect) {
                panel.setFrame(panelRect, display: true)
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.10
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1
                }
            } else if maxDelta > 16 {
                panel.alphaValue = 1
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.14
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(panelRect, display: true)
                }
            } else {
                panel.alphaValue = 1
                panel.orderFrontRegardless()
                panel.setFrame(panelRect, display: true)
            }
        }
    }

    private static func isSameScreen(_ a: NSRect, _ b: NSRect) -> Bool {
        let screenA = NSScreen.screens.first { $0.frame.intersects(a) }
        let screenB = NSScreen.screens.first { $0.frame.intersects(b) }
        return screenA != nil && screenA == screenB
    }
}

private final class BorderStrokeView: NSView {
    var borderWidth: CGFloat = 3
    var cornerRadius: CGFloat = 10
    var borderColor: NSColor = .systemBlue
    var insetPadding: CGFloat = 5
    var topExtra: CGFloat = 0
    var stackBadge: TileStackBadge?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.clear.setFill()
        dirtyRect.fill()

        let strokeInset = max(1.5, insetPadding - borderWidth * 0.5)
        let targetRect = NSRect(
            x: strokeInset,
            y: strokeInset,
            width: max(2, bounds.width - strokeInset * 2),
            height: max(2, bounds.height - topExtra - strokeInset * 2)
        )
        guard targetRect.width > 2, targetRect.height > 2 else { return }

        let path = NSBezierPath(
            roundedRect: targetRect,
            xRadius: cornerRadius,
            yRadius: cornerRadius
        )
        path.lineWidth = borderWidth
        borderColor.setStroke()
        path.stroke()

        if let badge = stackBadge, badge.totalCount > 1 {
            drawStackPill(badge: badge, borderTopY: targetRect.maxY, centerX: targetRect.midX)
        }
    }

    private func drawStackPill(badge: TileStackBadge, borderTopY: CGFloat, centerX: CGFloat) {
        let dotSize: CGFloat = 6
        let dotSpacing: CGFloat = 6
        let count = badge.totalCount
        let contentWidth = CGFloat(count) * dotSize + CGFloat(max(0, count - 1)) * dotSpacing
        let pillWidth = contentWidth + 16
        let pillHeight: CGFloat = 16

        let pillRect = NSRect(
            x: centerX - pillWidth * 0.5,
            y: borderTopY - pillHeight * 0.5,
            width: pillWidth,
            height: pillHeight
        )
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillHeight * 0.5, yRadius: pillHeight * 0.5)
        borderColor.setFill()
        pillPath.fill()

        let startX = pillRect.midX - contentWidth * 0.5
        let dotY = pillRect.midY - dotSize * 0.5

        for idx in 0..<count {
            let dotRect = NSRect(
                x: startX + CGFloat(idx) * (dotSize + dotSpacing),
                y: dotY,
                width: dotSize,
                height: dotSize
            )
            let dotPath = NSBezierPath(ovalIn: dotRect)
            if idx == badge.activeIndex {
                NSColor.white.setFill()
            } else {
                NSColor.white.withAlphaComponent(0.38).setFill()
            }
            dotPath.fill()
        }
    }
}

private extension NSColor {
    convenience init?(latticeHex hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 0.95)
    }
}
