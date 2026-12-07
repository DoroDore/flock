import CoreGraphics

/// Where a window an older Flock parked goes back to (`LegacyPerch`).
enum RestoreFrame {
    /// Where a parked window goes back to: its saved frame, unless that's now
    /// mostly off screen (its display went away). Then it's moved, and
    /// shrunk if needed, to fit the first visible frame (the main display's).
    /// All rects in AX space. Pure, unit-tested.
    static func frame(saved: CGRect, visibleFrames: [CGRect]) -> CGRect {
        guard visibleFraction(of: saved, displays: visibleFrames) < 0.5,
              let target = visibleFrames.first else { return saved }
        let width = min(saved.width, target.width)
        let height = min(saved.height, target.height)
        return CGRect(x: target.minX + (target.width - width) / 2,
                      y: target.minY + (target.height - height) / 2,
                      width: width, height: height)
    }

    /// The share of a window's area that is on any display, 0...1.
    static func visibleFraction(of frame: CGRect, displays: [CGRect]) -> Double {
        let total = frame.width * frame.height
        guard total > 0 else { return 0 }
        let onScreen = displays.reduce(CGFloat(0)) { sum, display in
            let overlap = frame.intersection(display)
            return sum + (overlap.isNull ? 0 : overlap.width * overlap.height)
        }
        return min(1, Double(onScreen / total))
    }
}
