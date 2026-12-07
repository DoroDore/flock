import AppKit
import SwiftUI

/// The one-time window that explains why Flock needs Accessibility and takes
/// you to the right place in System Settings.
struct PermissionView: View {
    @ObservedObject var permission: AccessibilityPermission

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "bird")
                    .font(.system(size: 28))
                Text("Flock needs Accessibility access")
                    .font(.title2.weight(.semibold))
            }

            Text("Flock reads window titles and positions, and raises and moves windows, through the Accessibility API. It never records your screen and doesn't need Screen Recording.")
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("1. Click **Open System Settings**.")
                Text("2. Turn on **Flock** under Accessibility.")
                Text("3. Come back here. This window closes by itself.")
            }
            .foregroundStyle(.secondary)

            HStack {
                if permission.isTrusted {
                    Label("Access granted", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("Waiting for access…", systemImage: "hourglass")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open System Settings") {
                    permission.requestPrompt()
                    permission.openSystemSettings()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

/// Hosts PermissionView in a regular window. Flock is a menu bar app, so it
/// has to activate itself for the window to come to the front.
@MainActor
final class PermissionWindowController {
    private let window: NSWindow
    private var closeObserver: NSObjectProtocol?

    init(permission: AccessibilityPermission) {
        window = NSWindow(contentViewController: NSHostingController(rootView: PermissionView(permission: permission)))
        window.title = "Welcome to Flock"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { FocusReturn.afterClosing() }
        }
    }

    func show() {
        FocusReturn.rememberFrontmost()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
    }
}
