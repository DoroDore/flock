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
    /// Brings both windows of a tiled pair forward and leaves `focus` focused.
    ///
    /// The partner goes first, so it ends up just below the focused window
    /// and above everything else. With two different apps, the focused app is
    /// activated only after macOS confirms the partner's app is frontmost:
    /// activation is asynchronous, and doing both at once can let the
    /// partner's activation land last and steal focus. That ordering can
    /// show as a brief flash. Activating an app also brings all its other
    /// windows forward, so the partner is raised again at the end.
    /// Bumped by every switch. A pair activation still waiting for its
    /// partner's app checks it before finishing, so a newer switch wins.
    private static var generation = 0

    /// Changes with every switch, so code that waits before activating can
    /// tell whether you've switched somewhere else meanwhile.
    static var switchCount: Int { generation }

    /// Call before every switch: any pair activation still in progress
    /// gives up instead of taking focus back later.
    static func cancelPending() {
        generation += 1
    }

    static func activatePair(focus: TrackedWindow, partner: TrackedWindow) {
        generation += 1
        let myGeneration = generation
        if focus.pid == partner.pid {
            // Same app: one activation, two raises (partner first).
            prepare(partner)
            raise(partner)
            activate(focus)
            return
        }

        var observer: NSObjectProtocol?
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
            // You've switched somewhere else meanwhile: don't steal focus back.
            guard myGeneration == generation else { return }
            activate(focus)
            // Making the focused app frontmost brings all its windows
            // forward, and another of them can cover the partner (Chrome's
            // other window over the right half). Raise the partner back on
            // top; it doesn't take focus. Once more after apps settle.
            partner.element.perform(kAXRaiseAction)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard myGeneration == generation else { return }
                partner.element.perform(kAXRaiseAction)
            }
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier == partner.pid else { return }
            MainActor.assumeIsolated { finish() }
        }
        activate(partner, followUp: false)
        // If the partner's app is already frontmost (no notification comes)
        // or macOS is slow, don't wait forever.
        let alreadyFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == partner.pid
        DispatchQueue.main.asyncAfter(deadline: .now() + (alreadyFront ? 0.03 : 0.25)) { finish() }
    }

    static func activate(_ window: TrackedWindow, followUp: Bool = true) {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else { return }

        prepare(window)

        let axApp = AXElement.application(pid: window.pid)
        let frontmost = axApp.set(kAXFrontmostAttribute, kCFBooleanTrue)
        let activated = app.activate()

        raise(window)
        Log.activation.debug("activate \(window.label, privacy: .public): AXFrontmost \(frontmost.rawValue), activate() \(activated)")

        // Some apps reorder their windows a moment after activating. Raise
        // once more after that settles, if focus didn't land where we wanted.
        guard followUp else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if axApp.focusedWindow != window.element { raise(window) }
        }
    }

    // MARK: One window at a time

    /// Brings just this window forward and focuses it, leaving its app's
    /// other windows where they are (`SkyLight`). Falls back to `activate`
    /// if that isn't available.
    static func bringForward(_ window: TrackedWindow) {
        prepare(window)
        guard SkyLight.bringForward(pid: window.pid, windowID: window.id) else { return activate(window) }
        raise(window)
        // Some apps reorder their windows a moment after activating: check
        // once things settle, unless you've switched somewhere else.
        let myGeneration = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard myGeneration == generation else { return }
            let focused = AXElement.application(pid: window.pid).focusedWindow
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier != window.pid
                    || focused != window.element else { return }
            Log.activation.info("bring forward \(window.label, privacy: .public) again: focus didn't land")
            _ = SkyLight.bringForward(pid: window.pid, windowID: window.id)
            raise(window)
        }
    }

    /// Brings both windows of a pair forward, one window each (no other
    /// windows of their apps), and leaves `focus` focused.
    static func bringPairForward(focus: TrackedWindow, partner: TrackedWindow) {
        prepare(partner)
        guard SkyLight.bringForward(pid: partner.pid, windowID: partner.id) else {
            return activatePair(focus: focus, partner: partner)
        }
        partner.element.perform(kAXRaiseAction)
        bringForward(focus)
    }

    /// Unhides the app and unminimizes the window, if needed.
    private static func prepare(_ window: TrackedWindow) {
        if let app = NSRunningApplication(processIdentifier: window.pid), app.isHidden { app.unhide() }
        if window.isMinimized {
            window.element.set(kAXMinimizedAttribute, kCFBooleanFalse)
        }
    }

    private static func raise(_ window: TrackedWindow) {
        let main = window.element.set(kAXMainAttribute, kCFBooleanTrue)
        let focused = window.element.set(kAXFocusedAttribute, kCFBooleanTrue)
        let raised = window.element.perform(kAXRaiseAction)
        if main != .success || raised != .success {
            Log.activation.notice("raise \(window.label, privacy: .public): main \(main.rawValue), focused \(focused.rawValue), raise \(raised.rawValue)")
        }
    }
}
