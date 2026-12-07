import AppKit
import ApplicationServices

/// Brings a window to the front and gives it keyboard focus, using public
/// APIs only.
///
/// Since macOS 14, app activation is "cooperative": a background app asking
/// to activate another app can be ignored. Two things make it reliable here:
/// 1. setting `AXFrontmost` on the target app through Accessibility, which
///    macOS honors for trusted assistive apps; and
/// 2. `NSRunningApplication.activate()` as a second route.
/// The window is raised after activation, because activating an app brings
/// forward *its* last key window, which may not be the one we want.
@MainActor
enum WindowActivator {
    static func activate(_ window: TrackedWindow) {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else { return }

        if app.isHidden { app.unhide() }
        if window.isMinimized {
            window.element.set(kAXMinimizedAttribute, kCFBooleanFalse)
        }

        let axApp = AXElement.application(pid: window.pid)
        axApp.set(kAXFrontmostAttribute, kCFBooleanTrue)
        app.activate()

        raise(window)

        // Some apps reorder their windows a moment after activating. Raise
        // once more after that settles, if focus didn't land where we wanted.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if axApp.focusedWindow != window.element { raise(window) }
        }
    }

    private static func raise(_ window: TrackedWindow) {
        window.element.set(kAXMainAttribute, kCFBooleanTrue)
        window.element.set(kAXFocusedAttribute, kCFBooleanTrue)
        window.element.perform(kAXRaiseAction)
    }
}
