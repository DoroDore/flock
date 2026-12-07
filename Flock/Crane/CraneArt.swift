import CoreGraphics

/// One flat fold of the crane: a polygon in a 100x100 box (y down) and a shade in -1...1.
struct CraneFacet { let points: [CGPoint]; let shade: Double }

/// Paper crane in side view, facing left, lit from the top-left.
///
/// Rendering contract: fill each facet in order with the shaded tint (shade < 0 mixes the tint
/// toward black by |shade|, shade > 0 toward white). To seal anti-aliasing seams, also stroke
/// each facet in its own fill colour (about 0.5px) right after filling it. Then, if
/// `strokeOpacity > 0`, stroke the same facet with a one-pixel hairline in the darkest shade at
/// that opacity, before moving to the next facet. That way later facets cover the creases of the
/// facets underneath. Pass the tint through `displayTint` first.
///
/// Fold groups for animation, back to front: back wing, tail, neck, head, body, front wing.
/// The wings, tail and neck each split along a centre crease, and every wing facet shares the
/// wing's root on the body's top ridge, so each group can fold about its root.
enum CraneArt {
    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    static let facets: [CraneFacet] = [
        // Back wing, rising from the ridge and leaning forward behind the front wing.
        CraneFacet(points: [p(38, 62), p(29, 28), p(48, 59)], shade: -0.06),
        CraneFacet(points: [p(48, 59), p(29, 28), p(60, 61)], shade: -0.30),
        // Tail, a long thin point rising to the right out of the body's lower back corner.
        CraneFacet(points: [p(54, 74), p(58, 67), p(96, 38)], shade: -0.24),
        CraneFacet(points: [p(58, 67), p(60, 60), p(96, 38)], shade: 0.06),
        // Neck, a long thin point rising to the left out of the body's lower front corner.
        CraneFacet(points: [p(44, 59), p(46, 66), p(17, 43.5), p(21, 40)], shade: 0.22),
        CraneFacet(points: [p(46, 66), p(48, 73), p(13, 47), p(17, 43.5)], shade: -0.06),
        // Head, reverse-folded forward and down into a beak.
        CraneFacet(points: [p(21, 40), p(16.5, 32.5), p(4, 56), p(13, 47)], shade: 0.10),
        CraneFacet(points: [p(16.5, 32.5), p(21, 40), p(17, 43.5)], shade: -0.30),
        // Body, a flat kite split by its centre folds.
        CraneFacet(points: [p(31, 62), p(51, 55), p(52, 64.5)], shade: 0.12),
        CraneFacet(points: [p(51, 55), p(72, 60.5), p(52, 64.5)], shade: -0.04),
        CraneFacet(points: [p(31, 62), p(52, 64.5), p(52, 76)], shade: -0.16),
        CraneFacet(points: [p(52, 64.5), p(72, 60.5), p(52, 76)], shade: -0.32),
        // Front wing, a broad triangle rising from the ridge and leaning back toward the tail.
        CraneFacet(points: [p(42, 60), p(72, 21), p(54, 61)], shade: 0.24),
        CraneFacet(points: [p(54, 61), p(72, 21), p(65, 60.5)], shade: 0.02),
    ]

    static let strokeOpacity: Double = 0.3

    /// Keeps extreme tints legible. A tint that is too light for a light background is moved
    /// down to a luminance cap, and one too dark for a dark background is moved up to a floor.
    /// Every channel shifts by the same amount, which keeps the hue and chroma. Other tints come
    /// back unchanged. Components are 0...1 sRGB.
    static func displayTint(r: Double, g: Double, b: Double, darkBackground: Bool) -> (r: Double, g: Double, b: Double) {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func clamp(_ c: Double) -> Double { min(max(c, 0), 1) }
        func luminance(_ d: Double) -> Double {
            0.2126 * lin(clamp(r + d)) + 0.7152 * lin(clamp(g + d)) + 0.0722 * lin(clamp(b + d))
        }
        let maxOnLight = 0.50, minOnDark = 0.12
        let y = luminance(0)
        let target: Double
        if darkBackground, y < minOnDark { target = minOnDark }
        else if !darkBackground, y > maxOnLight { target = maxOnLight }
        else { return (r, g, b) }
        // Find the shift d with luminance(d) == target. luminance is monotonic in d.
        var lo = -1.0, hi = 1.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if luminance(mid) < target { lo = mid } else { hi = mid }
        }
        let d = (lo + hi) / 2
        return (clamp(r + d), clamp(g + d), clamp(b + d))
    }
}
