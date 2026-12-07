import CoreGraphics

/// What one switcher card stands for: a single window, or a tiled pair shown
/// as one card. Pure, unit-tested.
enum SwitcherEntry: Equatable {
    case single(CGWindowID)
    /// `target` is the more recently used window of the pair: it gets focus
    /// when the card is chosen, and `partner` is raised first so both come
    /// forward. `left`/`right` give the on-screen order for drawing.
    case pair(target: CGWindowID, partner: CGWindowID, left: CGWindowID, right: CGWindowID)

    /// Every window this card covers.
    var windowIDs: [CGWindowID] {
        switch self {
        case let .single(id): return [id]
        case let .pair(_, _, left, right): return [left, right]
        }
    }

    /// The window focused when this card is chosen.
    var focusID: CGWindowID {
        switch self {
        case let .single(id): return id
        case let .pair(target, _, _, _): return target
        }
    }

    /// Builds the cards from windows in most-recently-used order. A pair
    /// takes the place of whichever of its windows was used most recently,
    /// and its other window doesn't get a card of its own.
    static func build(mruOrder: [CGWindowID], pairs: [WindowPair]) -> [SwitcherEntry] {
        var pairOf: [CGWindowID: WindowPair] = [:]
        for pair in pairs {
            pairOf[pair.left] = pair
            pairOf[pair.right] = pair
        }

        let listed = Set(mruOrder)
        var covered = Set<CGWindowID>()
        var entries: [SwitcherEntry] = []
        for id in mruOrder where !covered.contains(id) {
            if let pair = pairOf[id], let partner = pair.partner(of: id), listed.contains(partner) {
                entries.append(.pair(target: id, partner: partner, left: pair.left, right: pair.right))
                covered.insert(partner)
            } else {
                entries.append(.single(id))
            }
            covered.insert(id)
        }
        return entries
    }
}
