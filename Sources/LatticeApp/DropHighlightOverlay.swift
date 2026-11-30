import AppKit
import Foundation
import LatticeOrchestrator
import QuartzCore

private final class UnconstrainedDropPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Displays a translucent drop-target highlight and action pill while dragging a window.
@MainActor
public final class DropHighlightOverlayController {
    private let panel: NSPanel
    private let highlightView: DropHighlightCanvasView
    private var isShown = false
    private var lastTargetRect: NSRect?
    private var visibilityGeneration: UInt64 = 0

    public init() {
        let initialFrame = NSRect(x: 0, y: 0, width: 100, height: 100)
        self.highlightView = DropHighlightCanvasView(frame: initialFrame)

        let panel = UnconstrainedDropPanel(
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
        panel.contentView = highlightView
        self.panel = panel
    }

    public func update(_ state: DropHighlightState?) {
        guard let state,
              state.frameAppKit.width > 20,
              state.frameAppKit.height > 20
        else {
            if isShown {
                isShown = false
                lastTargetRect = nil
                visibilityGeneration &+= 1
                let expectedGen = visibilityGeneration
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.09
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 0
                } completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isShown, self.visibilityGeneration == expectedGen else { return }
                        self.panel.orderOut(nil)
                        self.panel.alphaValue = 1
                    }
                }
            } else {
                lastTargetRect = nil
                panel.orderOut(nil)
            }
            return
        }

        let rect = NSRect(
            x: state.frameAppKit.x,
            y: state.frameAppKit.y,
            width: state.frameAppKit.width,
            height: state.frameAppKit.height
        )
        highlightView.kind = state.kind
        highlightView.caption = state.caption
        highlightView.needsDisplay = true

        visibilityGeneration &+= 1
        if !isShown {
            isShown = true
            lastTargetRect = rect
            panel.setFrame(rect, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            let prevRect = lastTargetRect
            lastTargetRect = rect
            if prevRect == rect {
                panel.alphaValue = 1
                panel.orderFrontRegardless()
            } else if let prevRect, Self.isSameScreen(prevRect, rect) {
                panel.alphaValue = 1
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(rect, display: true)
                }
            } else {
                panel.setFrame(rect, display: true)
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.10
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1
                }
            }
        }
    }

    private static func isSameScreen(_ a: NSRect, _ b: NSRect) -> Bool {
        let screenA = NSScreen.screens.first { $0.frame.intersects(a) }
        let screenB = NSScreen.screens.first { $0.frame.intersects(b) }
        return screenA != nil && screenA == screenB
    }
}

private final class DropHighlightCanvasView: NSView {
    var kind: DropActionKind = .swap
    var caption: String = ""

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.clear.setFill()
        dirtyRect.fill()

        let insetRect = bounds.insetBy(dx: 4, dy: 4)
        guard insetRect.width > 8, insetRect.height > 8 else { return }

        let accent: NSColor = switch kind {
        case .stack: .systemBlue
        case .swap: .systemIndigo
        case .moveToScreen: .systemTeal
        case .splitNewTile: .systemGreen
        }

        let path = NSBezierPath(roundedRect: insetRect, xRadius: 12, yRadius: 12)
        accent.withAlphaComponent(0.16).setFill()
        path.fill()

        accent.withAlphaComponent(0.88).setStroke()
        path.lineWidth = 3
        path.stroke()

        guard !caption.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (caption as NSString).size(withAttributes: attrs)
        let pillWidth = min(insetRect.width - 24, textSize.width + 28)
        let pillHeight: CGFloat = 32
        let pillRect = NSRect(
            x: insetRect.midX - pillWidth * 0.5,
            y: insetRect.midY - pillHeight * 0.5,
            width: pillWidth,
            height: pillHeight
        )

        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillHeight * 0.5, yRadius: pillHeight * 0.5)
        accent.withAlphaComponent(0.92).setFill()
        pillPath.fill()

        let textRect = NSRect(
            x: pillRect.midX - textSize.width * 0.5,
            y: pillRect.midY - textSize.height * 0.5,
            width: textSize.width,
            height: textSize.height
        )
        (caption as NSString).draw(in: textRect, withAttributes: attrs)
    }
}
