import AppKit

/// Flock is a menu bar app: to show its Settings, Tag or Welcome window it
/// has to make itself the active app. When that window closes, give focus
/// back to the app you were using instead of leaving Flock active with no
/// window and nowhere for your typing to go.
@MainActor
enum FocusReturn {
    private static var previous: NSRunningApplication?

    /// Call just before Flock activates itself to show a window.
    static func rememberFrontmost() {
        guard let front = NSWorkspace.shared.frontmostApplication, front != .current else { return }
        previous = front
    }

    /// Call when one of Flock's windows closes.
    static func afterClosing() {
        // Wait a turn of the run loop so the closing window is gone.
        DispatchQueue.main.async {
            let stillOpen = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
            guard !stillOpen else { return }
            if let previous, !previous.isTerminated {
                previous.activate()
            } else {
                NSApp.hide(nil)
            }
            previous = nil
        }
    }
}
