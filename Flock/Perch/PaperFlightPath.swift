import CoreGraphics
import Foundation

/// Where the sheet of paper is, and what it looks like, as a parked window
/// flies to the perch. Pure, unit-tested.
///
/// At progress 0 the sheet is the window: same place, same size. Through
/// the flight it shrinks, a corner folds over, and it turns into a small
/// diamond as it arcs up to the crane, fading out just as the crane folds
/// up on the branch. Bringing a window back plays it from 1 to 0. Drive
/// progress linearly; each part eases itself.
///
/// For the first `appear` of the way the sheet sits still on the window
/// and only fades in, so it can cross-fade with the window: parking hides
/// the window as the sheet appears; coming back puts the window under the
/// sheet as it lands, then the sheet fades away.
enum PaperFlightPath {
    struct Frame: Equatable {
        /// In screen points, top-left origin (AX space).
        let center: CGPoint
        let size: CGSize
        /// Degrees, clockwise.
        let rotation: CGFloat
        /// How far the dog-eared corner has folded over, 0...1.
        let fold: Double
        /// How pale the paper is: 1 is nearly white, 0 the crane's colour.
        let paleness: Double
        let opacity: Double
        let iconOpacity: Double
    }

    /// The diamond the sheet ends as, relative to the crane's box: about
    /// the size of the crane's body, centred on it.
    static let endScale: CGFloat = 0.5
    static let endCenter = CGPoint(x: 0.52, y: 0.62)

    static func frame(at progress: Double, from window: CGRect, to crane: CGRect,
                      appear: Double = 0.08) -> Frame {
        let t = min(max(progress, 0), 1)
        // Everything but the fade runs over the rest of the way.
        let p = step(t, appear, 1)
        let move = easeInOut(p)

        // An arc: the sheet rises toward the branch's height first, then
        // glides along to the crane, never above it (that's the menu bar).
        let start = CGPoint(x: window.midX, y: window.midY)
        let end = CGPoint(x: crane.minX + crane.width * endCenter.x, y: crane.minY + crane.height * endCenter.y)
        let control = CGPoint(x: start.x + (end.x - start.x) * 0.2, y: end.y + (start.y - end.y) * 0.15)
        let center = bezier(start, control, end, CGFloat(move))

        // Shrinks by the same factor every frame, which looks steady rather
        // than collapsing at the start; and squares up on the way.
        let endSide = max(4, crane.width * endScale)
        let shrink = CGFloat(p)
        let width = max(1, window.width) * pow(endSide / max(1, window.width), shrink)
        let height = max(1, window.height) * pow(endSide / max(1, window.height), shrink)

        return Frame(
            center: center,
            size: CGSize(width: width, height: height),
            rotation: 45 * CGFloat(easeInOut(step(p, 0.3, 0.85))),
            fold: easeInOut(step(p, 0.05, 0.6)),
            paleness: 1 - easeInOut(step(p, 0.2, 0.9)),
            opacity: easeOut(step(t, 0, appear)) * (1 - easeIn(step(t, 0.78, 1))),
            iconOpacity: 1 - easeInOut(step(p, 0.25, 0.55))
        )
    }

    // MARK: Helpers

    private static func step(_ t: Double, _ a: Double, _ b: Double) -> Double {
        min(max((t - a) / (b - a), 0), 1)
    }

    private static func easeIn(_ x: Double) -> Double { x * x }
    private static func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
    private static func easeInOut(_ x: Double) -> Double {
        x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    private static func bezier(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * b.x + t * t * c.x,
                       y: u * u * a.y + 2 * u * t * b.y + t * t * c.y)
    }
}
