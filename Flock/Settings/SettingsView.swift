import AppKit
import SwiftUI

/// Settings: the switcher and perch shortcuts.
struct SettingsView: View {
    @State var shortcut: Shortcut
    @State var perchShortcut: Shortcut
    let onChange: (Shortcut) -> Void
    let onPerchChange: (Shortcut) -> Void
    let onRecordingChange: (Bool) -> Void

    /// The switcher is checked first, so an identical perch shortcut would never fire.
    private var clashes: Bool {
        var logic = SwitcherKeyLogic(shortcut: shortcut, perchShortcut: perchShortcut)
        return logic.handle(.keyDown(keyCode: perchShortcut.keyCode, flags: perchShortcut.holdMask)).action != .perch
    }

    var body: some View {
        // A plain stack, not a grouped Form: a Form scrolls internally and
        // reports no natural height, which collapses the window to its title bar.
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Window switcher")
                Spacer()
                ShortcutRecorder(shortcut: $shortcut, onRecordingChange: onRecordingChange)
                    .frame(width: 160, height: 24)
                Button("Reset") { shortcut = .defaultSwitcher }
                    .disabled(shortcut == .defaultSwitcher)
            }
            Text("Hold the modifier keys and press the key to cycle; add Shift to go backward. Release the modifiers to switch, or press Esc to cancel. The default is ⌥Tab, which leaves ⌘Tab free for Vorssaint.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider().padding(.vertical, 4)

            HStack {
                Text("Perch window")
                Spacer()
                ShortcutRecorder(shortcut: $perchShortcut, onRecordingChange: onRecordingChange)
                    .frame(width: 160, height: 24)
                Button("Reset") { perchShortcut = .defaultPerch }
                    .disabled(perchShortcut == .defaultPerch)
            }
            Text(clashes
                 ? "This is the same as the switcher shortcut, so it won't perch anything. Pick another."
                 : "Adds the window you're in (with its partner, if it's tiled) to the perch at the top right, or takes it off. The window stays where it is; click its crane to bring it forward.")
                .font(.caption)
                .foregroundStyle(clashes ? Color.red : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)

        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: shortcut) { _, newValue in onChange(newValue) }
        .onChange(of: perchShortcut) { _, newValue in onPerchChange(newValue) }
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
                perchShortcut: hotkey.perchShortcut ?? .defaultPerch,
                onChange: { [weak self] shortcut in
                    self?.hotkey.shortcut = shortcut
                    shortcut.saveAsSwitcher()
                },
                onPerchChange: { [weak self] shortcut in
                    self?.hotkey.perchShortcut = shortcut
                    shortcut.saveAsPerch()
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
