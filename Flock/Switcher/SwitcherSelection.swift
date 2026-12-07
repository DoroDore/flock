/// Which card is selected while the switcher is open. Pure, unit-tested.
struct SwitcherSelection: Equatable {
    let count: Int
    private(set) var index: Int

    /// Opening forward selects the previous window (index 1), like Cmd-Tab,
    /// so a quick tap swaps between your two most recent windows. Opening
    /// backward selects the oldest.
    ///
    /// `currentIsFirst` is false when the window you're in isn't in the list
    /// (the desktop, or an app with no switchable window). Then the first
    /// card is already "the previous window", so forward starts there.
    init(count: Int, backward: Bool, currentIsFirst: Bool = true) {
        self.count = count
        if count <= 1 {
            index = 0
        } else if backward {
            index = count - 1
        } else {
            index = currentIsFirst ? 1 : 0
        }
    }

    /// Moves one card, wrapping around at either end.
    mutating func move(backward: Bool) {
        guard count > 0 else { return }
        index = (index + (backward ? count - 1 : 1)) % count
    }

    mutating func select(_ newIndex: Int) {
        guard newIndex >= 0, newIndex < count else { return }
        index = newIndex
    }
}
