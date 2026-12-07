import AppKit

/// The menu bar icon: the perch's paper crane (`CraneArt`) as a one-colour
/// template image, so macOS tints it for light and dark menu bars. A
/// template can't use colour, so the folds that catch the light are drawn
/// half see-through instead of paler.
enum CraneMenuBarIcon {
    /// The crane's extent in `CraneArt`'s 100x100 box, with a little margin.
    private static let box = CGRect(x: 2.5, y: 19.5, width: 95, height: 58)
    /// Folds lighter than this show as the lit side.
    private static let litShade = 0.05
    private static let litAlpha: CGFloat = 0.5

    static func image(height: CGFloat = 15) -> NSImage {
        let size = NSSize(width: (height * box.width / box.height).rounded(), height: height)
        // Drawn on demand, so it's sharp at any backing scale.
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: context, scale: height / box.height)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Flock"
        return image
    }

    private static func draw(in context: CGContext, scale: CGFloat) {
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        let paths = CraneArt.facets.map { facet -> CGPath in
            let path = CGMutablePath()
            path.addLines(between: facet.points)
            path.closeSubpath()
            return path
        }
        // A solid silhouette, outlined 1pt wider so the thin neck, head and
        // tail still show at menu bar size. Sharp joins keep the paper's points.
        let black = NSColor.black.cgColor
        context.setFillColor(black)
        context.setStrokeColor(black)
        context.setLineWidth(1 / scale)
        context.setLineJoin(.miter)
        context.setMiterLimit(3)
        for path in paths {
            context.addPath(path)
            context.drawPath(using: .fillStroke)
        }
        // Then each fold on top, in order, replacing what's under it: the
        // lit ones half see-through, the rest solid.
        context.setBlendMode(.copy)
        for (facet, path) in zip(CraneArt.facets, paths) {
            context.setFillColor(facet.shade > litShade ? NSColor.black.withAlphaComponent(litAlpha).cgColor : black)
            context.addPath(path)
            context.fillPath()
        }
    }
}
