import CoreGraphics

/// One flat piece of the branch: a polygon in points (y down, origin at the tip end's top-left of the art box) and a shade in -1...1 (same mixing rule as the crane: negative toward black, positive toward white).
struct BranchFacet { enum Kind { case wood, leaf }; let kind: Kind; let points: [CGPoint]; let shade: Double }

/// A faceted paper branch that grows in from the right screen edge and tapers to a tip on the left.
///
/// Rendering contract (same as CraneArt): fill each facet in order with its base colour mixed by
/// `shade`, stroke it in its own fill colour (about 0.5px) to seal seams, then stroke a one-pixel
/// hairline at `strokeOpacity` in that kind's darkest facet shade minus 0.15. Draw the branch
/// before the cranes. A very soft drop shadow under the whole perch (branch and cranes in one
/// transparency layer, offset 1pt down, blur 3) keeps it legible on busy backgrounds.
///
/// Geometry is a pure function of `length` (no randomness). Knot x positions are laid out from the
/// cut end with fixed, index-keyed spacing, so a longer branch keeps its knots near the screen edge
/// and adds new ones toward the tip; droop and taper are proportional, so they ease smoothly as
/// `length` changes rather than jumping.
enum BranchArt {
    /// Height of the art box in points.
    static let height: CGFloat = 16

    static let strokeOpacity: Double = 0.3

    // MARK: Tuning
    private static let cutY: CGFloat = 9.0          // centreline height at the cut end
    private static let tipThickness: CGFloat = 1.7
    private static let knotSpacing: CGFloat = 36
    private static let perchSink: CGFloat = 0.5     // feet sink this far into the top face

    private static func cutThickness(_ length: CGFloat) -> CGFloat {
        6.0 + 1.1 * min(1, max(0, (length - 70) / 530))
    }

    /// Deterministic hash in 0...1 for knot `i` and channel `c`.
    private static func hash(_ i: Int, _ c: Int) -> CGFloat {
        var h = UInt32(truncatingIfNeeded: i &* 374_761_393 &+ c &* 668_265_263)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        h ^= h >> 16
        return CGFloat(h & 0xFFFF) / 65535
    }

    // MARK: Spine

    private struct Node { let x: CGFloat; let y: CGFloat; let half: CGFloat }

    /// Centreline droop from the cut end toward the tip, with a slight upturn near the tip.
    private static func centre(_ x: CGFloat, _ length: CGFloat) -> CGFloat {
        let t = x / length                          // 0 at tip, 1 at cut
        let droop = min(2.7, 1.2 + length / 300)
        var y = cutY + droop * pow(1 - t, 1.3)
        // A long, slow undulation keyed to the distance from the cut, so it does not slide as the branch grows.
        let d = length - x
        y += 0.75 * (sin(d / 140 + 0.6) - sin(0.6))
        let lift: CGFloat = 1.0, reach: CGFloat = 30
        if x < reach { y -= lift * pow(1 - x / reach, 2) }
        return y
    }

    private static func half(_ x: CGFloat, _ length: CGFloat) -> CGFloat {
        let t = x / length
        return (tipThickness + (cutThickness(length) - tipThickness) * pow(t, 0.85)) / 2
    }

    private static func nodes(_ length: CGFloat) -> [Node] {
        var xs: [CGFloat] = [length]
        var i = 0
        var x = length
        while true {
            let step = knotSpacing * (0.78 + 0.44 * hash(i, 1))
            x -= step
            if x < 16 { break }
            xs.append(x)
            i += 1
        }
        // Finer facets toward the tip, where the wood curls up and thins fastest.
        if xs.last! > 27 { xs.append(18) }
        xs.append(8)
        xs.append(0)
        return xs.enumerated().map { k, x in
            let wob = (k == 0 || x == 0) ? 0 : (hash(k, 2) - 0.5) * 0.9
            return Node(x: x, y: centre(x, length) + wob, half: x == 0 ? 0.3 : half(x, length))
        }
    }

    /// Linear interpolation along the node polyline (nodes run cut end -> tip); `f` maps (centreY, half) to a y.
    private static func sample(_ ns: [Node], _ x: CGFloat, _ f: (CGFloat, CGFloat) -> CGFloat) -> CGFloat {
        guard let first = ns.first, let last = ns.last else { return 0 }
        if x >= first.x { return f(first.y, first.half) }
        for k in 0..<(ns.count - 1) where ns[k + 1].x <= x {
            let a = ns[k], b = ns[k + 1]
            let u = (x - b.x) / max(0.0001, a.x - b.x)
            return f(b.y + (a.y - b.y) * u, b.half + (a.half - b.half) * u)
        }
        return f(last.y, last.half)
    }

    // MARK: Facets

    static func facets(length: CGFloat) -> [BranchFacet] {
        let n = nodes(length)
        var out: [BranchFacet] = []
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

        // Leaves that hang behind the wood go first.
        let below = { (x: CGFloat) in sample(n, x) { c, h in c + h } }
        let top = { (x: CGFloat) in sample(n, x) { c, h in c - h } }
        out += leaf(base: p(13, below(13) - 0.6), tip: p(2.6, 15.7), width: 3.9, bend: -0.8, lightSide: false)
        if length > 90 {
            out += leaf(base: p(length - 3, below(length - 3) - 0.8), tip: p(length - 12.5, 15.7), width: 3.4, bend: -0.6, lightSide: false)
        }

        // Wood: three bands per segment (lit top, side, shaded underside).
        for k in 0..<(n.count - 1) {
            let a = n[k], b = n[k + 1]               // a nearer the cut, b nearer the tip
            let slope = (a.y - b.y) / max(1, a.x - b.x) // > 0 rises toward the cut
            let tilt = Double(max(-0.08, min(0.08, -slope * 1.5)))
            func band(_ node: Node, _ f: CGFloat) -> CGPoint { p(node.x, node.y - node.half + 2 * node.half * f) }
            let r1: CGFloat = 0.34, r2: CGFloat = 0.68
            let alt = k % 2 == 0 ? 0.02 : -0.04
            // top face
            out.append(BranchFacet(kind: .wood, points: [band(a, 0), band(b, 0), band(b, r1), band(a, r1)], shade: 0.26 + tilt + alt))
            // side, split along a diagonal crease
            out.append(BranchFacet(kind: .wood, points: [band(a, r1), band(b, r1), band(a, r2)], shade: 0.0 + tilt + alt))
            out.append(BranchFacet(kind: .wood, points: [band(b, r1), band(b, r2), band(a, r2)], shade: -0.08 + tilt + alt))
            // underside
            out.append(BranchFacet(kind: .wood, points: [band(a, r2), band(b, r2), band(b, 1), band(a, 1)], shade: -0.34 + tilt + alt))
        }

        // Twig off the top near the tip, carrying one leaf; and a leaf off the tip itself.
        let tx: CGFloat = 24
        let twigEnd = p(18.5, 5.4)
        out.append(BranchFacet(kind: .wood, points: [p(tx + 2.0, top(tx + 2.0) + 0.6), p(tx - 0.4, top(tx - 0.4) + 0.6), twigEnd], shade: 0.16))
        out.append(BranchFacet(kind: .wood, points: [p(tx + 2.0, top(tx + 2.0) + 0.6), twigEnd, p(tx + 0.9, top(tx + 0.9) + 0.1)], shade: -0.16))
        out += leaf(base: twigEnd, tip: p(9.5, 0.5), width: 3.9, bend: 0.8, lightSide: true)
        out += leaf(base: p(6.5, top(6.5) + 0.4), tip: p(0.3, 3.2), width: 3.5, bend: 0.7, lightSide: true)
        return out
    }

    /// A leaf as two triangles split along a midrib, with the rib bowed by `bend` points.
    private static func leaf(base: CGPoint, tip: CGPoint, width: CGFloat, bend: CGFloat, lightSide: Bool) -> [BranchFacet] {
        let dx = tip.x - base.x, dy = tip.y - base.y
        let len = max(0.001, (dx * dx + dy * dy).squareRoot())
        let nx = -dy / len, ny = dx / len           // unit normal
        let mid = CGPoint(x: base.x + dx * 0.45 + nx * bend, y: base.y + dy * 0.45 + ny * bend)
        let s1 = CGPoint(x: mid.x + nx * width / 2, y: mid.y + ny * width / 2)
        let s2 = CGPoint(x: mid.x - nx * width / 2, y: mid.y - ny * width / 2)
        // The side whose normal points up (negative y) catches the light.
        let s1Up = ny < 0
        let up = s1Up ? s1 : s2, down = s1Up ? s2 : s1
        return [
            BranchFacet(kind: .leaf, points: [base, up, tip, mid], shade: lightSide ? 0.18 : 0.04),
            BranchFacet(kind: .leaf, points: [base, mid, tip, down], shade: lightSide ? -0.14 : -0.26),
        ]
    }

    /// Where a crane standing at x rests its feet: the y of the branch's top surface there.
    /// (Returned a hair below the top edge so the feet sit into the wood rather than on a line.)
    static func perchY(at x: CGFloat, length: CGFloat) -> CGFloat {
        sample(nodes(length), x) { c, h in c - h } + perchSink
    }

    /// The y of the branch's underside at x, where a hanging string comes out.
    static func undersideY(at x: CGFloat, length: CGFloat) -> CGFloat {
        sample(nodes(length), x) { c, h in c + h }
    }

    /// The shortest branch `facets(length:)` draws well. A shorter one (while
    /// it grows in or slides away) is this one, partly off the screen edge.
    static let minimumLength: CGFloat = 60

    /// Base colours (sRGB 0...1) for wood and leaves, in light and dark appearance.
    static func baseColor(_ kind: BranchFacet.Kind, dark: Bool) -> (r: Double, g: Double, b: Double) {
        switch (kind, dark) {
        case (.wood, false): return (0.47, 0.35, 0.26)
        case (.wood, true):  return (0.63, 0.50, 0.39)
        case (.leaf, false): return (0.44, 0.63, 0.33)
        case (.leaf, true):  return (0.52, 0.71, 0.40)
        }
    }

    /// x positions (from the tip) where cranes should NOT stand, e.g. over leaves near the tip: return the leftmost x a crane's centre may use.
    static func firstPerchX(length: CGFloat) -> CGFloat { min(37, length / 2) }
}

