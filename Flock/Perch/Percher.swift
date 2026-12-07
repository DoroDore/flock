import AppKit
import ApplicationServices

/// Keeps the perch: windows you want one click away, each a crane on the
/// branch.
///
/// Perching never moves, hides or minimizes a window: it stays exactly
/// where it is, and Mission Control, the Dock and Cmd-Tab treat it like any
/// other window. It just drops behind the window you were in before
/// (`sendBack`). Clicking its crane brings it forward (`bringForward`), on
/// its own, not with the rest of its app's windows; clicking again sends it
/// back. A window in a tiled pair is perched with its partner, and the two
/// move together.
///
/// (Flock used to *park* windows instead, tucking them out of sight; see
/// `LegacyPerch` for putting back any that version left behind.)
@MainActor
final class Percher {
    /// How long a minimized window takes to come out of the Dock, at most.
    private static let outOfDockTimeout: TimeInterval = 1.0
    /// A just-perched window drops back once its paper has appeared over it.
    private static let sendBackDelay: TimeInterval = 0.06

    let store: PerchStore
    private let tracker: WindowTracker

    init(store: PerchStore, tracker: WindowTracker) {
        self.store = store
        self.tracker = tracker
    }

    /// Call after the tracker has started. Drops perched windows that went
    /// away while Flock wasn't running (their app quit, or the ID now
    /// belongs to some other app's window).
    func start() {
        let owners = Self.windowOwners()
        for item in store.items {
            for perched in item.windows where owners[perched.windowID] != perched.pid || !Self.isRunning(perched) {
                Log.perch.info("\(perched.appName, privacy: .public) window perched earlier is gone")
                store.forget(windowID: perched.windowID)
            }
        }
    }

    // MARK: Perching

    /// Perches the window you're in (with its pair partner, if it's tiled),
    /// or takes it off the perch if it's already there.
    func toggleFrontmost() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let focused = AXElement.application(pid: app.processIdentifier).focusedWindow,
              let id = focused.windowID else {
            Log.perch.info("Nothing to perch: no focused window")
            return
        }
        if let item = store.item(containing: id) {
            Log.perch.notice("unperched \(item.windows.map(\.appName).joined(separator: " + "), privacy: .public)")
            store.remove(item.id)
        } else {
            perch(id)
        }
    }

    func perch(_ id: CGWindowID) {
        guard let window = tracker.refresh(id), !store.isPerched(id) else { return }
        // A tiled pair perches as one crane, left window first.
        var members = [window]
        if let pair = tracker.pairs.first(where: { $0.left == id || $0.right == id }),
           let partnerID = pair.partner(of: id), !store.isPerched(partnerID),
           let partner = tracker.refresh(partnerID) {
            members = pair.left == id ? [window, partner] : [partner, window]
        }
        let item = PerchItem(windows: members.map(Self.record), focusID: id)
        store.add(item)
        Log.perch.notice("perched \(members.map(\.label).joined(separator: " + "), privacy: .public)")
        // Out of your way until you click its crane.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sendBackDelay) { [weak self] in
            guard let self, isInFront(item) else { return }
            sendBack(item)
        }
    }

    func remove(_ id: PerchItem.ID) {
        store.remove(id)
    }

    func clear() {
        store.removeAll()
    }

    private static func record(_ window: TrackedWindow) -> PerchedWindow {
        PerchedWindow(windowID: window.id, pid: window.pid, bundleID: window.bundleID,
                      appName: window.appName, title: window.title)
    }

    // MARK: Bringing forward

    /// Brings an item's windows to the front: unhides its app or
    /// unminimizes it if needed, raises a pair's partner too, and leaves
    /// `focus` (default: the window focused when it was perched) focused.
    func bringForward(_ item: PerchItem, focus: CGWindowID? = nil) {
        let windows = item.windowIDs.compactMap { tracker.refresh($0) }
        guard !windows.isEmpty else { return }
        WindowActivator.cancelPending()
        let focusID = focus ?? item.focusID
        let focusWindow = windows.first { $0.id == focusID } ?? windows[0]
        let partner = windows.first { $0.id != focusWindow.id }
        let bring = { [weak self] in
            guard let self else { return }
            // Fresh copies: a window that was minimized isn't any more.
            let focusNow = tracker.refresh(focusWindow.id) ?? focusWindow
            if let partner {
                WindowActivator.bringPairForward(focus: focusNow, partner: tracker.refresh(partner.id) ?? partner)
                tracker.noteActivated(partner.id)
            } else {
                WindowActivator.bringForward(focusNow)
            }
            tracker.noteActivated(focusNow.id)
        }

        // A window coming out of the Dock can't be raised or focused until
        // it's all the way out (most of a second): until then its app's
        // other windows win (Claude's main window over a popped-out one).
        let minimized = windows.filter(\.element.isMinimized).map(\.element)
        guard !minimized.isEmpty else { return bring() }
        for window in windows where window.element.isMinimized {
            if let app = NSRunningApplication(processIdentifier: window.pid), app.isHidden { app.unhide() }
            window.element.set(kAXMinimizedAttribute, kCFBooleanFalse)
        }
        let switches = WindowActivator.switchCount
        Self.poll(Self.outOfDockTimeout, { minimized.allSatisfy { !$0.isMinimized } }) { _ in
            // You've switched somewhere else meanwhile: leave it.
            guard WindowActivator.switchCount == switches else { return }
            bring()
        }
    }

    /// You're in one of the item's windows right now.
    func isInFront(_ item: PerchItem) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
              item.windows.contains(where: { $0.pid == app.processIdentifier }),
              let focused = AXElement.application(pid: app.processIdentifier).focusedWindow?.windowID else {
            return false
        }
        return item.contains(focused)
    }

    /// Puts an item's windows back behind the window you were in before
    /// them (and its partner, if it's tiled): that window comes forward and
    /// gets focus. macOS has no way to push a window to the back, so this is
    /// as far back as it goes; nothing gets hidden or moved.
    ///
    /// Returns false if there was nothing to send it behind (it's the only
    /// window you can see), and it stays in front.
    @discardableResult
    func sendBack(_ item: PerchItem) -> Bool {
        let onScreen = WindowTracker.onScreenWindowIDs()
        // Other perched windows don't count: sending one back mustn't bring
        // another forward.
        func usable(_ window: TrackedWindow) -> Bool {
            !item.contains(window.id) && !store.isPerched(window.id) && window.isVisible
                && onScreen.contains(window.id)
        }
        let candidates = tracker.orderedWindows.filter(usable)
        guard let previous = candidates.first else {
            Log.perch.info("nothing to send the perched window behind")
            return false
        }
        WindowActivator.cancelPending()
        var front = [previous]
        if let pair = tracker.pairs.first(where: { $0.left == previous.id || $0.right == previous.id }),
           let partnerID = pair.partner(of: previous.id), let partner = tracker.windows[partnerID], usable(partner) {
            WindowActivator.bringPairForward(focus: previous, partner: partner)
            tracker.noteActivated(partnerID)
            front.append(partner)
        } else {
            WindowActivator.bringForward(previous)
        }
        tracker.noteActivated(previous.id)

        // The window you were in may not cover the perched one (it's on
        // another display, or small). Then the most recent window that does
        // goes over it too, without taking focus.
        let perchedFrames = item.windowIDs.compactMap { tracker.windows[$0]?.frame }
        func covers(_ window: TrackedWindow) -> Bool { perchedFrames.contains { $0.intersects(window.frame) } }
        if !front.contains(where: covers),
           let cover = candidates.first(where: { candidate in covers(candidate) && !front.contains { $0.id == candidate.id } }) {
            let switches = WindowActivator.switchCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                guard WindowActivator.switchCount == switches else { return }
                cover.element.perform(kAXRaiseAction)
                // Raising can pull focus within the app; keep it where it was.
                for window in front.reversed() where window.pid == cover.pid { window.element.perform(kAXRaiseAction) }
            }
        }
        return true
    }

    // MARK: Tracker events

    /// A perched window closed (or its app quit): its crane goes. A pair
    /// that loses a window becomes a single.
    func windowRemoved(_ window: TrackedWindow) {
        store.forget(windowID: window.id)
    }

    func windowTitleChanged(_ window: TrackedWindow) {
        if store.isPerched(window.id) { store.updateTitle(window.title, windowID: window.id) }
    }

    // MARK: Helpers

    /// The window's app is still the one that owned it: process IDs can be
    /// reused, so check the bundle ID too.
    private static func isRunning(_ perched: PerchedWindow) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: perched.pid), !app.isTerminated else { return false }
        return app.bundleIdentifier == perched.bundleID
    }

    /// Every window on every Space, with its owner's process ID.
    /// CGWindowList needs no Screen Recording for IDs and PIDs.
    private static func windowOwners() -> [CGWindowID: Int32] {
        guard let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var owners: [CGWindowID: Int32] = [:]
        for entry in info {
            if let id = entry[kCGWindowNumber as String] as? CGWindowID,
               let pid = entry[kCGWindowOwnerPID as String] as? pid_t {
                owners[id] = pid
            }
        }
        return owners
    }

    /// Checks `condition` every few milliseconds until it holds or
    /// `timeout` passes, then calls `done` with whether it held.
    private static func poll(_ timeout: TimeInterval, _ condition: @escaping @MainActor () -> Bool,
                             then done: @escaping @MainActor (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func check() {
            if condition() { return done(true) }
            guard Date() < deadline else { return done(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) { MainActor.assumeIsolated { check() } }
        }
        check()
    }
}
