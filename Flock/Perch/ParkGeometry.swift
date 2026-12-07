import CoreGraphics

/// Where parked windows go and where they come back to. Pure, unit-tested.
/// All rects are in AX space (top-left origin, y down).
///
/// Parking moves a window almost entirely off a display's bottom corner, as
/// AeroSpace does. macOS won't put a window fully off screen, and windows can
/// go below a display but not above it, so a bottom corner it is, with a
/// one-point sliver left showing.
enum ParkGeometry {
    /// How much of a parked window is left on the display, in points.
    static let sliver: CGFloat = 1

    /// Where to put a window's top-left corner to tuck it into a bottom
    /// corner of `display` (the display's full frame, not its visible frame).
    /// Bottom-right unless that would land the window on another display and
    /// bottom-left wouldn't (or would less).
    static func cornerOrigin(size: CGSize, display: CGRect, otherDisplays: [CGRect]) -> CGPoint {
        cornerOrigins(size: size, display: display, otherDisplays: otherDisplays)[0]
    }

    /// Both bottom corners, best first: the one that puts less of the window
    /// on another display. Ties go to bottom-right.
    ///
    /// macOS won't leave a window's title bar below the screen: it pulls the
    /// window back up until some of it shows (about 150pt). So the overlap is
    /// judged where the window will really end up, not where it's sent.
    static func cornerOrigins(size: CGSize, display: CGRect, otherDisplays: [CGRect]) -> [CGPoint] {
        let right = CGPoint(x: display.maxX - sliver, y: display.maxY - sliver)
        let left = CGPoint(x: display.minX - size.width + sliver, y: display.maxY - sliver)
        let clampedTop = max(display.minY, display.maxY - min(size.height, 150))
        func overlap(_ origin: CGPoint) -> CGFloat {
            area(of: CGRect(origin: CGPoint(x: origin.x, y: clampedTop), size: size), on: otherDisplays)
        }
        return overlap(left) < overlap(right) ? [left, right] : [right, left]
    }

    /// The share of a window's area that is on any display, 0...1.
    static func visibleFraction(of frame: CGRect, displays: [CGRect]) -> Double {
        let total = frame.width * frame.height
        guard total > 0 else { return 0 }
        return min(1, Double(area(of: frame, on: displays) / total))
    }

    /// The display that holds most of `frame`, or the nearest one if it's on
    /// none of them.
    static func display(for frame: CGRect, displays: [CGRect]) -> CGRect? {
        let best = displays.max { intersectionArea(frame, $0) < intersectionArea(frame, $1) }
        if let best, intersectionArea(frame, best) > 0 { return best }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return displays.min { distance(center, $0) < distance(center, $1) }
    }

    /// Where a restored window goes: its saved frame, unless that display has
    /// gone away (it's now mostly off screen). Then it's moved, and shrunk if
    /// needed, to fit the first visible frame (the main display's).
    static func restoreFrame(saved: CGRect, visibleFrames: [CGRect]) -> CGRect {
        guard visibleFraction(of: saved, displays: visibleFrames) < 0.5,
              let target = visibleFrames.first else { return saved }
        let width = min(saved.width, target.width)
        let height = min(saved.height, target.height)
        return CGRect(x: target.minX + (target.width - width) / 2,
                      y: target.minY + (target.height - height) / 2,
                      width: width, height: height)
    }

    // MARK: Helpers

    private static func area(of rect: CGRect, on displays: [CGRect]) -> CGFloat {
        displays.reduce(0) { $0 + intersectionArea(rect, $1) }
    }

    private static func intersectionArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}
