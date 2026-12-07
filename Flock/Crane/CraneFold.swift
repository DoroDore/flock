import CoreGraphics
import Foundation

/// The crane folding itself, played when a window parks, and backwards when
/// it comes back. Pure, unit-tested.
///
/// `pose(t)` is the crane at progress `t` in 0...1: 1 is `CraneArt` exactly,
/// 0 is a small, folded-up crane about to appear. The steps overlap: the
/// folded paper fades in and grows, the neck and tail swing up from along
/// the body, the head reverse-folds down into a beak, and last the wings
/// open up off the body's ridge. Drive `t` linearly; each step eases itself,
/// so the reverse is the same fold played backwards.
///
/// Facets keep their order, so the rendering contract in `CraneArt` holds
/// for every frame.
enum CraneFold {
    struct Pose {
        let facets: [CraneFacet]
        /// The whole crane's opacity.
        let opacity: Double
    }

    /// How the app tag under the crane comes in: it fades in and drops into
    /// place on its string.
    struct Tag {
        let opacity: Double
        /// How far above its resting place it is, in points.
        let lift: CGFloat
    }

    // `CraneArt.facets`, by fold group.
    static let backWing = 0...1
    static let tail = 2...3
    static let neck = 4...5
    static let head = 6...7
    static let frontWing = 12...13

    // MARK: Tuning (in CraneArt's 100x100 box, y down; angles in degrees, positive turns clockwise on screen)

    /// Everything grows from where the feet are.
    private static let keel = CGPoint(x: 52, y: 76)
    private static let startScale: CGFloat = 0.72
    /// The folded crane starts this far above the branch and settles onto it.
    private static let startLift: CGFloat = 6
    /// Wings fold about the ridge where they meet the body.
    private static let backWingHinge = (CGPoint(x: 38, y: 62), CGPoint(x: 60, y: 61))
    private static let frontWingHinge = (CGPoint(x: 42, y: 60), CGPoint(x: 65, y: 60.5))
    /// How open the wings are at the start (1 is fully open).
    private static let startWingOpen: CGFloat = 0.06
    /// The tail and neck start lying along the body and swing up about their roots.
    private static let tailPivot = CGPoint(x: 57, y: 67)
    private static let tailStartAngle: CGFloat = 34
    private static let neckPivot = CGPoint(x: 46, y: 66)
    private static let neckStartAngle: CGFloat = -32
    /// The head starts in line with the neck, then reverse-folds down.
    private static let headPivot = CGPoint(x: 17, y: 43.5)
    private static let headStartAngle: CGFloat = 52

    // When each step runs, as fractions of the whole fold.
    private static let fadeIn = (0.0, 0.25)
    private static let grow = (0.0, 0.55)
    private static let swing = (0.08, 0.62)
    private static let beak = (0.42, 0.78)
    private static let wings = (0.3, 1.0)
    private static let tagIn = (0.35, 0.85)

    // MARK: Poses

    /// The crane at progress `t` (clamped to 0...1). With `reduceMotion`,
    /// nothing moves: the finished crane just fades in.
    static func pose(_ t: Double, reduceMotion: Bool = false) -> Pose {
        let t = min(max(t, 0), 1)
        if t >= 1 { return Pose(facets: CraneArt.facets, opacity: 1) }
        if reduceMotion { return Pose(facets: CraneArt.facets, opacity: t) }

        let opacity = easeOut(step(t, fadeIn))
        let scale = startScale + (1 - startScale) * CGFloat(easeOut(step(t, grow)))
        let lift = startLift * (1 - CGFloat(easeOut(step(t, grow))))
        let swingLeft = 1 - CGFloat(easeInOut(step(t, swing)))
        let beakLeft = 1 - CGFloat(easeInOut(step(t, beak)))
        let open = startWingOpen + (1 - startWingOpen) * CGFloat(easeOut(step(t, wings)))

        let tailTurn = rotation(degrees: tailStartAngle * swingLeft, about: tailPivot)
        let neckTurn = rotation(degrees: neckStartAngle * swingLeft, about: neckPivot)
        let headTurn = rotation(degrees: headStartAngle * beakLeft, about: headPivot)
        let whole: (CGPoint) -> CGPoint = { p in
            CGPoint(x: keel.x + (p.x - keel.x) * scale, y: keel.y + (p.y - keel.y) * scale - lift)
        }

        let facets = CraneArt.facets.enumerated().map { index, facet -> CraneFacet in
            var shade = facet.shade
            let local: (CGPoint) -> CGPoint
            switch index {
            case backWing:
                local = { opened($0, hinge: backWingHinge, by: open) }
                // A wing lying nearly flat catches less light.
                shade -= Double(1 - open) * 0.12
            case frontWing:
                local = { opened($0, hinge: frontWingHinge, by: open) }
                shade -= Double(1 - open) * 0.12
            case tail:
                local = tailTurn
            case neck:
                local = neckTurn
            case head:
                local = { neckTurn(headTurn($0)) }
            default:
                local = { $0 }
            }
            return CraneFacet(points: facet.points.map { whole(local($0)) }, shade: shade)
        }
        return Pose(facets: facets, opacity: opacity)
    }

    /// The app tag at progress `t`.
    static func tag(_ t: Double, reduceMotion: Bool = false) -> Tag {
        let t = min(max(t, 0), 1)
        if reduceMotion { return Tag(opacity: t, lift: 0) }
        let x = easeOut(step(t, tagIn))
        return Tag(opacity: x, lift: 3 * CGFloat(1 - x))
    }

    // MARK: Helpers

    /// Where `t` is within `range`, as 0...1.
    private static func step(_ t: Double, _ range: (Double, Double)) -> Double {
        min(max((t - range.0) / (range.1 - range.0), 0), 1)
    }

    private static func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }

    private static func easeInOut(_ x: Double) -> Double {
        x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    private static func rotation(degrees: CGFloat, about c: CGPoint) -> (CGPoint) -> CGPoint {
        let a = degrees * .pi / 180
        let cs = cos(a), sn = sin(a)
        return { p in
            let dx = p.x - c.x, dy = p.y - c.y
            return CGPoint(x: c.x + dx * cs - dy * sn, y: c.y + dx * sn + dy * cs)
        }
    }

    /// A wing opened by `amount`: seen from the side, a flap folding about
    /// its hinge shortens toward the hinge line.
    private static func opened(_ p: CGPoint, hinge: (CGPoint, CGPoint), by amount: CGFloat) -> CGPoint {
        let (a, b) = hinge
        let dx = b.x - a.x, dy = b.y - a.y
        let u = ((p.x - a.x) * dx + (p.y - a.y) * dy) / (dx * dx + dy * dy)
        let foot = CGPoint(x: a.x + dx * u, y: a.y + dy * u)
        return CGPoint(x: foot.x + (p.x - foot.x) * amount, y: foot.y + (p.y - foot.y) * amount)
    }
}
