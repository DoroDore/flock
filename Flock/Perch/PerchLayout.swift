import CoreGraphics

/// Where everything on the perch goes: the branch's length, where each crane
/// stands on it, and where its app tag hangs. Pure, unit-tested.
///
/// The branch grows in from the right screen edge, so the panel is
/// `length` wide with its right edge on the screen's. Points are in the
/// panel's own space (top-left origin, y down). Tiles run left to right; a
/// tile is one crane, or two overlapping ones for a tiled pair.
enum PerchLayout {
    static let panelHeight: CGFloat = 50
    /// Top of the branch art inside the panel.
    static let artTop: CGFloat = 17
    static let singleSize: CGFloat = 30
    static let pairSize: CGFloat = 28
    /// The second crane of a pair stands this far right of the first.
    static let pairStep: CGFloat = 18
    /// Space between tiles.
    static let gap: CGFloat = 12
    /// Bare wood between the last crane and the screen edge.
    static let bareWood: CGFloat = 22
    static let badgeSize: CGFloat = 13
    /// Tag tops, below the art's top.
    static let badgeTop: CGFloat = 16
    /// The "+N" tag for cranes that don't fit.
    static let overflowWidth: CGFloat = 24
    /// A crane's keel (where its feet are) as a fraction of its box.
    static let keel = CGPoint(x: 0.52, y: 0.76)

    struct Bird: Equatable {
        /// The crane's box.
        let frame: CGRect
        /// Its app tag.
        let badge: CGRect
        /// Where the tag's string leaves the branch.
        let stringTop: CGPoint
    }

    struct Tile: Equatable {
        /// What a click or hover on this tile covers.
        let hitRect: CGRect
        let birds: [Bird]

        /// The same tile, `dx` further right.
        func shifted(by dx: CGFloat) -> Tile {
            Tile(hitRect: hitRect.offsetBy(dx: dx, dy: 0), birds: birds.map {
                Bird(frame: $0.frame.offsetBy(dx: dx, dy: 0), badge: $0.badge.offsetBy(dx: dx, dy: 0),
                     stringTop: CGPoint(x: $0.stringTop.x + dx, y: $0.stringTop.y))
            })
        }
    }

    struct Result: Equatable {
        /// The branch's length, which is also the panel's width.
        let length: CGFloat
        /// One per shown item, in order.
        let tiles: [Tile]
        /// How many items didn't fit (the last ones).
        let overflow: Int
        /// The "+N" tag, when there is overflow.
        let overflowTag: CGRect?
    }

    static func tileWidth(birds: Int) -> CGFloat {
        birds == 2 ? pairSize + pairStep : singleSize
    }

    /// The keel of each crane, from the tile's left edge.
    static func keelOffsets(birds: Int) -> [CGFloat] {
        birds == 2 ? [pairSize * keel.x, pairStep + pairSize * keel.x] : [singleSize * keel.x]
    }

    /// Lays out tiles with `birds[i]` cranes each (1 or 2), as many as fit
    /// in `maxLength`; the rest become a "+N" tag at the end.
    static func layout(birds: [Int], maxLength: CGFloat) -> Result {
        guard !birds.isEmpty else { return Result(length: 0, tiles: [], overflow: 0, overflowTag: nil) }
        let firstKeel = BranchArt.firstPerchX(length: .greatestFiniteMagnitude)

        // Tiles' left edges and the total length for the first n tiles,
        // with or without a "+N" tag.
        func lefts(_ n: Int) -> [CGFloat] {
            var x = firstKeel - keelOffsets(birds: birds[0])[0]
            return (0..<n).map { i in
                defer { x += tileWidth(birds: birds[i]) + gap }
                return x
            }
        }
        func length(_ n: Int, tag: Bool) -> CGFloat {
            let l = lefts(n)
            let end = (l.last ?? 0) + tileWidth(birds: birds[n - 1])
            return end + (tag ? gap + overflowWidth : 0) + bareWood
        }

        var shown = birds.count
        var tag = false
        if length(shown, tag: false) > maxLength {
            tag = true
            while shown > 1, length(shown, tag: true) > maxLength { shown -= 1 }
        }
        let total = (length(shown, tag: tag)).rounded(.up)

        let tiles = zip(lefts(shown), birds.prefix(shown)).map { left, count in
            let size = count == 2 ? pairSize : singleSize
            let birdList = keelOffsets(birds: count).map { offset -> Bird in
                let keelX = left + offset
                let perch = artTop + BranchArt.perchY(at: keelX, length: total)
                let frame = CGRect(x: keelX - keel.x * size, y: perch - keel.y * size, width: size, height: size)
                let badge = CGRect(x: keelX + 2 - badgeSize / 2, y: artTop + badgeTop,
                                   width: badgeSize, height: badgeSize)
                return Bird(frame: frame, badge: badge, stringTop: CGPoint(x: keelX + 2, y: perch + 2))
            }
            let width = tileWidth(birds: count)
            let hit = CGRect(x: left - 4, y: 0, width: width + 8, height: artTop + badgeTop + badgeSize + 3)
            return Tile(hitRect: hit, birds: birdList)
        }

        var overflowTag: CGRect?
        if tag {
            let x = (lefts(shown).last ?? 0) + tileWidth(birds: birds[shown - 1]) + gap
            overflowTag = CGRect(x: x, y: artTop + badgeTop, width: overflowWidth, height: badgeSize)
        }
        return Result(length: total, tiles: tiles, overflow: birds.count - shown, overflowTag: overflowTag)
    }
}
