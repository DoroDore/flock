import Foundation

/// A keyboard shortcut: modifier keys you hold plus one key you press.
///
/// Modifier bits are the same in AppKit (`NSEvent.ModifierFlags`) and
/// CoreGraphics (`CGEventFlags`): shift 1<<17, control 1<<18, option 1<<19,
/// command 1<<20. So one raw value works for both.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt16
    var modifiers: UInt64
    /// What to show for the key, e.g. "Tab" or "`". Saved at record time,
    /// since turning a key code into a character depends on the layout.
    var keyLabel: String

    static let shift: UInt64 = 1 << 17
    static let control: UInt64 = 1 << 18
    static let option: UInt64 = 1 << 19
    static let command: UInt64 = 1 << 20
    static let relevantModifiers = shift | control | option | command
    /// The modifiers you hold while switching (everything except Shift).
    static let holdModifiers = control | option | command

    static let tabKeyCode: UInt16 = 48
    static let escapeKeyCode: UInt16 = 53
    static let returnKeyCode: UInt16 = 36
    static let leftArrowKeyCode: UInt16 = 123
    static let rightArrowKeyCode: UInt16 = 124
    static let pKeyCode: UInt16 = 35

    /// Option-Tab: Cmd-Tab stays with macOS (or another switcher).
    static let defaultSwitcher = Shortcut(keyCode: tabKeyCode, modifiers: option, keyLabel: "Tab")

    /// Control-Option-P parks the frontmost window. Option alone would
    /// steal a typed character (⌥P is π), and ⌃⌥ is free in most apps.
    static let defaultPark = Shortcut(keyCode: pKeyCode, modifiers: control | option, keyLabel: "P")

    /// Control-Option-Shift-P brings back the window parked most recently:
    /// the park shortcut, plus Shift.
    static let defaultRestore = Shortcut(keyCode: pKeyCode, modifiers: control | option | shift, keyLabel: "P")

    /// The modifiers that must stay held while the switcher is open.
    var holdMask: UInt64 { modifiers & Self.holdModifiers }

    /// A valid switcher shortcut needs at least one of Control, Option, Command,
    /// because releasing them is what commits the switch.
    var isValidForSwitcher: Bool { holdMask != 0 }

    var displayString: String {
        var s = ""
        if modifiers & Self.control != 0 { s += "⌃" }
        if modifiers & Self.option != 0 { s += "⌥" }
        if modifiers & Self.shift != 0 { s += "⇧" }
        if modifiers & Self.command != 0 { s += "⌘" }
        return s + keyLabel
    }
}

extension Shortcut {
    private static let switcherKey = "switcherShortcut"
    private static let parkKey = "parkShortcut"
    private static let restoreKey = "restoreShortcut"

    static func loadSwitcher(from defaults: UserDefaults = .standard) -> Shortcut {
        load(switcherKey, default: .defaultSwitcher, from: defaults)
    }

    func saveAsSwitcher(to defaults: UserDefaults = .standard) {
        save(Self.switcherKey, to: defaults)
    }

    /// The same rule as the switcher (at least one of ⌃⌥⌘), so a plain
    /// letter can never become a hotkey that eats typing.
    static func loadPark(from defaults: UserDefaults = .standard) -> Shortcut {
        load(parkKey, default: .defaultPark, from: defaults)
    }

    func saveAsPark(to defaults: UserDefaults = .standard) {
        save(Self.parkKey, to: defaults)
    }

    static func loadRestore(from defaults: UserDefaults = .standard) -> Shortcut {
        load(restoreKey, default: .defaultRestore, from: defaults)
    }

    func saveAsRestore(to defaults: UserDefaults = .standard) {
        save(Self.restoreKey, to: defaults)
    }

    private static func load(_ key: String, default fallback: Shortcut, from defaults: UserDefaults) -> Shortcut {
        guard let data = defaults.data(forKey: key),
              let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data),
              shortcut.isValidForSwitcher else { return fallback }
        return shortcut
    }

    private func save(_ key: String, to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) }
    }
}
