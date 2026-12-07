import Foundation

/// The switcher's keyboard state machine, separate from the event tap so it
/// can be unit-tested with plain values.
///
/// With the default Option-Tab:
/// - Option down, Tab → open (selects the previous window)
/// - Tab again → next, Shift-Tab → previous; ← and → work too
/// - release Option → switch to the selected window
/// - Esc → close without switching; Return → switch now
///
/// It also watches for two plain one-press hotkeys: the park shortcut
/// (default ⌃⌥P), which parks the frontmost window on the perch, and the
/// bring-back shortcut (default ⌃⌥⇧P), which brings back the window parked
/// most recently.
struct SwitcherKeyLogic {
    enum Input: Equatable {
        /// `isRepeat`: an autorepeat from holding the key down.
        case keyDown(keyCode: UInt16, flags: UInt64, isRepeat: Bool = false)
        case keyUp(keyCode: UInt16, flags: UInt64)
        case flagsChanged(flags: UInt64)
    }

    enum Action: Equatable {
        case begin(backward: Bool)
        case cycle(backward: Bool)
        case commit
        case cancel
        /// The park shortcut was pressed (never while the switcher is open).
        case park
        /// The bring-back shortcut was pressed (never while the switcher is open).
        case restoreLast
    }

    struct Output: Equatable {
        /// true: drop the event so the frontmost app never sees it.
        var swallow: Bool
        var action: Action?

        static let pass = Output(swallow: false, action: nil)
    }

    var shortcut: Shortcut
    /// nil turns the park hotkey off.
    var parkShortcut: Shortcut?
    /// nil turns the bring-back hotkey off.
    var restoreShortcut: Shortcut?
    private(set) var isActive = false
    /// Keys whose key-down we swallowed. Their key-ups get swallowed too, so
    /// no app sees a key-up without its key-down.
    private var swallowedKeys: Set<UInt16> = []

    init(shortcut: Shortcut, parkShortcut: Shortcut? = nil, restoreShortcut: Shortcut? = nil) {
        self.shortcut = shortcut
        self.parkShortcut = parkShortcut
        self.restoreShortcut = restoreShortcut
    }

    /// Closes the switcher from outside (for example, a mouse click picked a
    /// card). Key-ups still pending stay swallowed.
    mutating func reset() {
        isActive = false
    }

    mutating func handle(_ input: Input) -> Output {
        switch input {
        case let .keyDown(keyCode, flags, isRepeat):
            return keyDown(keyCode, flags: flags, isRepeat: isRepeat)

        case let .keyUp(keyCode, _):
            if swallowedKeys.remove(keyCode) != nil { return Output(swallow: true, action: nil) }
            return .pass

        case let .flagsChanged(flags):
            // Never swallow modifier changes: apps must see Option go up, or
            // they'd think it's stuck down.
            guard isActive, flags & shortcut.holdMask != shortcut.holdMask else { return .pass }
            isActive = false
            return Output(swallow: false, action: .commit)
        }
    }

    private mutating func keyDown(_ keyCode: UInt16, flags: UInt64, isRepeat: Bool) -> Output {
        if keyCode == shortcut.keyCode, let backward = matchesTrigger(flags: flags) {
            if isActive {
                // Holding the key down cycles through the cards.
                swallowedKeys.insert(keyCode)
                return Output(swallow: true, action: .cycle(backward: backward))
            }
            // A repeat never opens the switcher: the key was already down,
            // either before the modifiers (so it isn't the shortcut) or from
            // a switch that just ended. Repeats of a key we swallowed stay
            // swallowed until its key-up.
            if isRepeat {
                return swallowedKeys.contains(keyCode) ? Output(swallow: true, action: nil) : .pass
            }
            swallowedKeys.insert(keyCode)
            isActive = true
            return Output(swallow: true, action: .begin(backward: backward))
        }

        // The one-press hotkeys: exact modifiers, so ⌃⌥⇧P isn't ⌃⌥P. Park
        // wins if both are set to the same keys.
        let hotkeys: [(Shortcut?, Action)] = [(parkShortcut, .park), (restoreShortcut, .restoreLast)]
        if !isActive, let action = hotkeys.first(where: { hotkey, _ in
            hotkey.map { keyCode == $0.keyCode && flags == $0.modifiers } ?? false
        })?.1 {
            if isRepeat {
                // Holding it acts once; eat the repeats of our own press.
                return swallowedKeys.contains(keyCode) ? Output(swallow: true, action: nil) : .pass
            }
            swallowedKeys.insert(keyCode)
            return Output(swallow: true, action: action)
        }

        guard isActive else {
            if swallowedKeys.contains(keyCode) {
                // Still held from the switch that just ended (for example
                // Option released before Tab, or Return held): eat its
                // repeats so they don't type into the window you switched to.
                if isRepeat { return Output(swallow: true, action: nil) }
                // A fresh press: whatever key-up we were waiting for was lost.
                swallowedKeys.remove(keyCode)
            }
            return .pass
        }

        // Active, but the hold modifiers aren't down: we missed their release
        // (for example while macOS had the tap disabled). Close the stale
        // switcher and let the key through instead of eating all typing.
        if flags & shortcut.holdMask != shortcut.holdMask {
            isActive = false
            return Output(swallow: false, action: .cancel)
        }

        swallowedKeys.insert(keyCode)

        switch keyCode {
        case Shortcut.escapeKeyCode:
            isActive = false
            return Output(swallow: true, action: .cancel)
        case Shortcut.returnKeyCode:
            isActive = false
            return Output(swallow: true, action: .commit)
        case Shortcut.leftArrowKeyCode:
            return Output(swallow: true, action: .cycle(backward: true))
        case Shortcut.rightArrowKeyCode:
            return Output(swallow: true, action: .cycle(backward: false))
        default:
            // Swallow other keys while open so Option-letter doesn't type
            // a symbol into the app behind the switcher.
            return Output(swallow: true, action: nil)
        }
    }

    /// nil if the flags don't match the shortcut; otherwise whether this
    /// press goes backward (Shift added to a shortcut that doesn't use Shift).
    private func matchesTrigger(flags: UInt64) -> Bool? {
        let held = flags & Shortcut.holdModifiers
        guard held == shortcut.holdMask else { return nil }
        let shortcutUsesShift = shortcut.modifiers & Shortcut.shift != 0
        let shiftDown = flags & Shortcut.shift != 0
        if shortcutUsesShift { return shiftDown ? false : nil }
        return shiftDown
    }
}
