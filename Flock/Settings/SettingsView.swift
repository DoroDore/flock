import AppKit
import SwiftUI

/// Settings: for now, just the switcher shortcut.
struct SettingsView: View {
    @State var shortcut: Shortcut
    let onChange: (Shortcut) -> Void
    let onRecordingChange: (Bool) -> Void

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
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: shortcut) { _, newValue in onChange(newValue) }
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
                onChange: { [weak self] shortcut in
                    self?.hotkey.shortcut = shortcut
                    shortcut.saveAsSwitcher()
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
