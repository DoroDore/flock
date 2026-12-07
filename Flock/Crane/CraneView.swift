import AppKit
import SwiftUI

/// Draws the paper crane from `CraneArt`'s facets, tinted with `tint`.
///
/// Follows the rendering contract in `CraneArt`: each facet is filled with
/// the tint shaded toward black or white, stroked in its own colour to seal
/// anti-aliasing seams, then given a faint crease line. The tint first goes
/// through `displayTint`, so very pale or very dark colours stay visible on
/// the panel's background.
///
/// `fold` below 1 draws the crane partway through folding itself up (see
/// `CraneFold`). `overdraw` leaves room around the art, as a fraction of its
/// size on each side, for the parts that swing outside its box mid-fold.
struct CraneView: View {
    let tint: NSColor
    var fold: Double = 1
    var reduceMotion = false
    var overdraw: CGFloat = 0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let isDark = colorScheme == .dark
        let base = Self.components(of: tint, dark: isDark)
        let shown = CraneArt.displayTint(r: base.r, g: base.g, b: base.b, darkBackground: isDark)
        let pixel = 1 / max(1, displayScale)
        let pose = CraneFold.pose(fold, reduceMotion: reduceMotion)
        Canvas { context, size in
            let side = min(size.width, size.height)
            let scale = side / (1 + 2 * overdraw) / 100
            let inset = side * overdraw / (1 + 2 * overdraw)
            let darkest = CraneArt.facets.map(\.shade).min() ?? 0
            let crease = Self.color(Self.shaded(shown, darkest)).opacity(CraneArt.strokeOpacity)
            let style = StrokeStyle(lineWidth: 0.5 * pixel, lineJoin: .round)
            let creaseStyle = StrokeStyle(lineWidth: pixel, lineJoin: .round)
            for facet in pose.facets {
                var path = Path()
                path.addLines(facet.points.map { CGPoint(x: inset + $0.x * scale, y: inset + $0.y * scale) })
                path.closeSubpath()
                let fill = Self.color(Self.shaded(shown, facet.shade))
                context.fill(path, with: .color(fill))
                context.stroke(path, with: .color(fill), style: style)
                if CraneArt.strokeOpacity > 0 {
                    context.stroke(path, with: .color(crease), style: creaseStyle)
                }
            }
        }
        .opacity(pose.opacity)
        .accessibilityHidden(true)
    }

    typealias RGB = (r: Double, g: Double, b: Double)

    /// Mixes toward black for a negative shade, toward white for a positive one.
    static func shaded(_ c: RGB, _ shade: Double) -> RGB {
        let t = min(1, abs(shade)), target = shade < 0 ? 0.0 : 1.0
        return (c.r + (target - c.r) * t, c.g + (target - c.g) * t, c.b + (target - c.b) * t)
    }

    static func color(_ c: RGB) -> Color {
        Color(.sRGB, red: c.r, green: c.g, blue: c.b)
    }

    /// sRGB components, resolving system colours (which differ in light and
    /// dark) for the panel's appearance.
    static func components(of color: NSColor, dark: Bool) -> RGB {
        var resolved = color
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        let c = resolved.usingColorSpace(.sRGB) ?? NSColor.gray
        return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }
}
