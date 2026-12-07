import AppKit
import ApplicationServices

/// Tracks whether Flock is trusted for Accessibility, without polling.
///
/// macOS posts the distributed notification `com.apple.accessibility.api`
/// whenever any app's Accessibility trust changes. The new state isn't always
/// readable the instant it arrives, so we re-check a moment later (twice, to
/// be safe). That's a short one-shot delay, not a loop.
@MainActor
final class AccessibilityPermission: ObservableObject {
    @Published private(set) var isTrusted: Bool = AXIsProcessTrusted()
    /// Called on the main thread when `isTrusted` flips.
    var onChange: ((Bool) -> Void)?

    private var token: NSObjectProtocol?

    init() {
        token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                for delay in [0.3, 1.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.recheck() }
                }
            }
        }
    }

    private func recheck() {
        let trusted = AXIsProcessTrusted()
        guard trusted != isTrusted else { return }
        isTrusted = trusted
        onChange?(trusted)
    }

    /// Shows the system prompt that adds Flock to the Accessibility list
    /// (with its switch off) and offers to open System Settings.
    func requestPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Opens System Settings → Privacy & Security → Accessibility.
    func openSystemSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }
}
