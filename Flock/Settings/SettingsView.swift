import AppKit
import SwiftUI

/// Settings: the switcher and perch shortcuts, and launching at login.
struct SettingsView: View {
    @State var shortcut: Shortcut
    @State var parkShortcut: Shortcut
    @State var restoreShortcut: Shortcut
    let onChange: (Shortcut) -> Void
    let onParkChange: (Shortcut) -> Void
    let onRestoreChange: (Shortcut) -> Void
    let onRecordingChange: (Bool) -> Void
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginItemMessage: String?

    /// A shortcut that would never fire, because the switcher (checked
    /// first) or the park shortcut takes the same keys.
    private func clashes(_ shortcut: Shortcut, expecting action: SwitcherKeyLogic.Action) -> Bool {
        var logic = SwitcherKeyLogic(shortcut: self.shortcut, parkShortcut: parkShortcut,
                                     restoreShortcut: restoreShortcut)
        return logic.handle(.keyDown(keyCode: shortcut.keyCode, flags: shortcut.modifiers)).action != action
    }

    var body: some View {
        // A plain stack, not a grouped Form: a Form scrolls internally and
        // reports no natural height, which collapses the window to its title bar.
        VStack(alignment: .leading, spacing: 12) {
            shortcutRow("Window switcher", $shortcut, default: .defaultSwitcher)
            caption("Hold the modifier keys and press the key to cycle; add Shift to go backward. Release the modifiers to switch, or press Esc to cancel. The default is ⌥Tab, which leaves ⌘Tab free for Vorssaint.")

            Divider().padding(.vertical, 4)

            let parkClashes = clashes(parkShortcut, expecting: .park)
            shortcutRow("Park window", $parkShortcut, default: .defaultPark)
            caption(parkClashes
                    ? "This is the same as the switcher shortcut, so it won't park anything. Pick another."
                    : "Moves the window you're in (with its partner, if it's tiled) into the Dock, with a crane on the perch at the top right. Click the crane to bring it back.",
                    warning: parkClashes)

            let restoreClashes = clashes(restoreShortcut, expecting: .restoreLast)
            shortcutRow("Bring back last parked", $restoreShortcut, default: .defaultRestore)
            caption(restoreClashes
                    ? "This is the same as another shortcut above, so it won't bring anything back. Pick another."
                    : "Brings back the window you parked most recently, as if you clicked its crane.",
                    warning: restoreClashes)

            Divider().padding(.vertical, 4)

            Toggle("Open Flock at login", isOn: $launchAtLogin)
                .disabled(!LaunchAtLogin.isInstalled)
            caption(loginItemMessage ?? (LaunchAtLogin.isInstalled
                    ? "Starts Flock when you log in, in the menu bar."
                    : "Install Flock in Applications first (scripts/install.sh), so the copy that opens at login is the one that stays put."))
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: shortcut) { _, newValue in onChange(newValue) }
        .onChange(of: parkShortcut) { _, newValue in onParkChange(newValue) }
        .onChange(of: restoreShortcut) { _, newValue in onRestoreChange(newValue) }
        .onChange(of: launchAtLogin) { _, newValue in
            // Only when you flip it: snapping it back to the real state below
            // (say it still needs approval) mustn't undo what was just done.
            guard newValue != LaunchAtLogin.isEnabled else { return }
            loginItemMessage = LaunchAtLogin.set(newValue)
            launchAtLogin = LaunchAtLogin.isEnabled
        }
        // The window is kept between showings, and you may have approved or
        // removed the login item in System Settings meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin = LaunchAtLogin.isEnabled
            if launchAtLogin { loginItemMessage = nil }
        }
    }

    private func shortcutRow(_ title: String, _ binding: Binding<Shortcut>, default fallback: Shortcut) -> some View {
        HStack {
            Text(title)
            Spacer()
            ShortcutRecorder(shortcut: binding, onRecordingChange: onRecordingChange)
                .frame(width: 160, height: 24)
            Button("Reset") { binding.wrappedValue = fallback }
                .disabled(binding.wrappedValue == fallback)
        }
    }

    private func caption(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(warning ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    private let hotkey: HotkeyTap

    init(hotkey: HotkeyTap) {
        self.hotkey = hotkey
    }

    func show() {
        if window == nil {
            let view = SettingsView(
                shortcut: hotkey.shortcut,
                parkShortcut: hotkey.parkShortcut ?? .defaultPark,
                restoreShortcut: hotkey.restoreShortcut ?? .defaultRestore,
                onChange: { [weak self] shortcut in
                    self?.hotkey.shortcut = shortcut
                    shortcut.saveAsSwitcher()
                },
                onParkChange: { [weak self] shortcut in
                    self?.hotkey.parkShortcut = shortcut
                    shortcut.saveAsPark()
                },
                onRestoreChange: { [weak self] shortcut in
                    self?.hotkey.restoreShortcut = shortcut
                    shortcut.saveAsRestore()
                },
                onRecordingChange: { [weak self] recording in
                    self?.hotkey.isSuspended = recording
                }
            )
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Flock Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            // Backstop: whatever the recorder did, the switcher is live again
            // once Settings closes.
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.hotkey.isSuspended = false
                    FocusReturn.afterClosing()
                }
            }
            self.window = window
        }
        FocusReturn.rememberFrontmost()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
        hotkey.isSuspended = false
    }
}
