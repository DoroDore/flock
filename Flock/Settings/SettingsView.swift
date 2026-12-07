import AppKit
import SwiftUI

/// Settings: the switcher and park shortcuts, and how parked windows hide.
struct SettingsView: View {
    @State var shortcut: Shortcut
    @State var parkShortcut: Shortcut
    let onChange: (Shortcut) -> Void
    let onParkChange: (Shortcut) -> Void
    let onRecordingChange: (Bool) -> Void
    @AppStorage(Parker.keepOutOfMissionControlKey) private var keepOutOfMissionControl = true

    /// The switcher is checked first, so an identical park shortcut would never fire.
    private var clashes: Bool {
        var logic = SwitcherKeyLogic(shortcut: shortcut, parkShortcut: parkShortcut)
        return logic.handle(.keyDown(keyCode: parkShortcut.keyCode, flags: parkShortcut.holdMask)).action != .park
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
                Text("Park window")
                Spacer()
                ShortcutRecorder(shortcut: $parkShortcut, onRecordingChange: onRecordingChange)
                    .frame(width: 160, height: 24)
                Button("Reset") { parkShortcut = .defaultPark }
                    .disabled(parkShortcut == .defaultPark)
            }
            Text(clashes
                 ? "This is the same as the switcher shortcut, so it won't park anything. Pick another."
                 : "Moves the window you're in (with its partner, if it's tiled) to the perch at the top right. Click its crane to bring it back.")
                .font(.caption)
                .foregroundStyle(clashes ? Color.red : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider().padding(.vertical, 4)

            Toggle("Keep parked windows out of Mission Control", isOn: $keepOutOfMissionControl)
            Text(keepOutOfMissionControl
                 ? "A parked window whose app has other windows open is minimized, so Mission Control doesn't make room for it. It comes back out of the Dock."
                 : "A parked window whose app has other windows open is tucked into a corner. It flies back from its crane, but Mission Control makes room for it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: shortcut) { _, newValue in onChange(newValue) }
        .onChange(of: parkShortcut) { _, newValue in onParkChange(newValue) }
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
                onChange: { [weak self] shortcut in
                    self?.hotkey.shortcut = shortcut
                    shortcut.saveAsSwitcher()
                },
                onParkChange: { [weak self] shortcut in
                    self?.hotkey.parkShortcut = shortcut
                    shortcut.saveAsPark()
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
