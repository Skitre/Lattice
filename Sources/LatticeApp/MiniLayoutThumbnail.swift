import LatticeCore
import SwiftUI

/// Renders a crisp miniature preview of a layout preset adapted to a display's aspect ratio.
struct MiniLayoutThumbnail: View {
    let mode: LayoutMode
    let tileCount: Int
    let bounds: Rect
    let sideMainRatio: Double
    let isSelected: Bool

    var body: some View {
        let aspect = aspectRatio
        Canvas { context, size in
            let frameRect = CGRect(origin: .zero, size: size)
            let outerPath = RoundedRectangle(cornerRadius: 4).path(in: frameRect)
            context.fill(
                outerPath,
                with: .color(isSelected ? Color.white.opacity(0.18) : Color.secondary.opacity(0.10))
            )

            let rects = LayoutEngine.previewRects(
                mode: mode,
                tileCount: tileCount,
                bounds: bounds,
                sideMainRatio: sideMainRatio
            )

            for (index, norm) in rects.enumerated() {
                let r = CGRect(
                    x: norm.x * size.width,
                    y: norm.y * size.height,
                    width: max(2, norm.width * size.width),
                    height: max(2, norm.height * size.height)
                )
                let tilePath = RoundedRectangle(cornerRadius: 2).path(in: r)
                let fill: Color = {
                    if isSelected {
                        return index == 0 ? Color.white : Color.white.opacity(0.68)
                    }
                    return index == 0 ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.45)
                }()
                context.fill(tilePath, with: .color(fill))
            }
        }
        .frame(width: 26 * aspect, height: 26)
    }

    private var aspectRatio: CGFloat {
        guard bounds.height > 1 else { return 1.45 }
        let raw = CGFloat(bounds.width / bounds.height)
        return min(1.85, max(0.62, raw))
    }
}
