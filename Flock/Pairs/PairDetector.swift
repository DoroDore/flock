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
    ///   - previous: the pairs from the last check. Any that still fit are
    ///     kept as they were, before new pairs are formed. With tiles
    ///     stacked on the same halves, several pairings fit the geometry
    ///     equally well; keeping the established ones stops pairs swapping
    ///     partners every time something moves.
    static func detectPairs(windows: [Window],
                            screens: [CGRect],
                            previous: [WindowPair] = [],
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

        /// The pair a and b would form, if they fit side by side.
        func fit(_ a: Tile, _ b: Tile) -> WindowPair? {
            guard a.id != b.id, a.screen == b.screen, a.touchesLeft != b.touchesLeft else { return nil }
            let (left, right) = a.touchesLeft ? (a, b) : (b, a)
            let gap = right.frame.minX - left.frame.maxX
            guard gap >= -tolerance.edge, gap <= tolerance.gap else { return nil }
            return WindowPair(left: left.id, right: right.id)
        }

        var used = Set<CGWindowID>()
        var pairs: [WindowPair] = []

        // 1. Keep established pairs that still fit, unless a newer window
        //    has taken over one of their halves (you tiled something new on
        //    top). Windows that were already in a pair don't count as
        //    newcomers, so stacked established pairs stay as they were.
        let tileByID = Dictionary(tiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rank = Dictionary(tiles.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let previouslyPaired = Set(previous.flatMap { [$0.left, $0.right] })

        // Each newcomer covers at most one pair: the one whose window on that
        // side was on top until now (the most recent). Older pairs stacked
        // behind it stay as they were.
        let fitting: [(pair: WindowPair, left: Tile, right: Tile)] = previous.compactMap { old in
            guard let a = tileByID[old.left], let b = tileByID[old.right],
                  let pair = fit(a, b), pair == old else { return nil }
            return (pair, a, b)
        }
        var displaced = Set<WindowPair>()
        for t in tiles where !previouslyPaired.contains(t.id) {
            let r = rank[t.id]!
            let covered = fitting.filter { entry in
                guard !displaced.contains(entry.pair) else { return false }
                if t.touchesLeft { return r < rank[entry.left.id]! && fit(t, entry.right) != nil }
                return r < rank[entry.right.id]! && fit(entry.left, t) != nil
            }
            // The covered pair is the one whose same-side window ranks highest.
            let top = covered.min { a, b in
                let sideA = t.touchesLeft ? a.left.id : a.right.id
                let sideB = t.touchesLeft ? b.left.id : b.right.id
                return rank[sideA]! < rank[sideB]!
            }
            if let top { displaced.insert(top.pair) }
        }

        for entry in fitting where !displaced.contains(entry.pair) {
            guard !used.contains(entry.left.id), !used.contains(entry.right.id) else { continue }
            pairs.append(entry.pair)
            used.formUnion([entry.left.id, entry.right.id])
        }

        // 2. Pair the rest greedily in MRU order: each window joins at most one pair.
        for a in tiles where !used.contains(a.id) {
            for b in tiles where !used.contains(b.id) {
                guard let pair = fit(a, b) else { continue }
                pairs.append(pair)
                used.formUnion([a.id, b.id])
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
