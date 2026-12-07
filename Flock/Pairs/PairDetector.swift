import CoreGraphics

/// Two windows tiled side by side on one display.
struct WindowPair: Hashable {
    let left: CGWindowID
    let right: CGWindowID

    func contains(_ id: CGWindowID) -> Bool { left == id || right == id }
    func partner(of id: CGWindowID) -> CGWindowID? {
        id == left ? right : (id == right ? left : nil)
    }
}

/// Finds tiled pairs from window geometry alone. A pure function with no
/// AppKit or AX dependencies, so it is fully unit-tested.
///
/// Two windows form a pair when, on the same display:
/// 1. both are full height (top and bottom edges match the display's
///    visible frame, within `edge` points);
/// 2. one touches the left edge and the other the right edge;
/// 3. the gap between them is small (macOS's tiling margin), or they overlap
///    by at most `edge`.
/// The split ratio doesn't matter: macOS 15+ lets you drag the divider, so
/// 60/40 and 70/30 count as pairs too.
enum PairDetector {
    struct Window {
        let id: CGWindowID
        /// Frame in AX space (top-left origin), same space as the screens.
        let frame: CGRect
    }

    struct Tolerance {
        /// How far an edge may sit from the display edge and still "touch" it.
        /// Covers macOS tiling margins (System Settings → Desktop & Dock →
        /// "Tiled windows have margins") and apps that round their sizes.
        var edge: CGFloat = 24
        /// The widest gap allowed between the two windows.
        var gap: CGFloat = 40
        /// Each window must be at least this fraction of the display width.
        var minWidthFraction: CGFloat = 0.15

        static let standard = Tolerance()
    }

    /// - Parameters:
    ///   - windows: visible windows, most recently used first. When several
    ///     windows could pair (stacked tiles), the most recent ones win.
    ///   - screens: each display's visible frame, in AX space.
    static func detectPairs(windows: [Window],
                            screens: [CGRect],
                            tolerance: Tolerance = .standard) -> [WindowPair] {
        // Annotate each window with its display and which edges it touches.
        struct Tile {
            let id: CGWindowID
            let frame: CGRect
            let screen: Int
            let touchesLeft: Bool
            let touchesRight: Bool
        }

        let tiles: [Tile] = windows.compactMap { window in
            guard let screen = screenIndex(for: window.frame, screens: screens) else { return nil }
            let visible = screens[screen]
            let f = window.frame
            let near = { (a: CGFloat, b: CGFloat) in abs(a - b) <= tolerance.edge }

            let fullHeight = near(f.minY, visible.minY) && near(f.maxY, visible.maxY)
            let touchesLeft = near(f.minX, visible.minX)
            let touchesRight = near(f.maxX, visible.maxX)
            let wideEnough = f.width >= visible.width * tolerance.minWidthFraction

            // A full-width window (touching both sides) is maximized, not tiled.
            guard fullHeight, wideEnough, touchesLeft != touchesRight else { return nil }
            return Tile(id: window.id, frame: f, screen: screen,
                        touchesLeft: touchesLeft, touchesRight: touchesRight)
        }

        // Greedy in MRU order: each window joins at most one pair.
        var used = Set<CGWindowID>()
        var pairs: [WindowPair] = []
        for a in tiles where !used.contains(a.id) {
            for b in tiles where b.id != a.id && !used.contains(b.id) && b.screen == a.screen {
                guard a.touchesLeft != b.touchesLeft else { continue }
                let (left, right) = a.touchesLeft ? (a, b) : (b, a)
                let gap = right.frame.minX - left.frame.maxX
                guard gap >= -tolerance.edge, gap <= tolerance.gap else { continue }

                pairs.append(WindowPair(left: left.id, right: right.id))
                used.insert(a.id)
                used.insert(b.id)
                break
            }
        }
        return pairs
    }

    /// The display a window is on: the one it overlaps most.
    static func screenIndex(for frame: CGRect, screens: [CGRect]) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (index, screen) in screens.enumerated() {
            let overlap = screen.intersection(frame)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > 0, area > (best?.area ?? 0) { best = (index, area) }
        }
        return best?.index
    }
}
