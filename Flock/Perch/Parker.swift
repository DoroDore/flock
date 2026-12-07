import AppKit
import ApplicationServices

/// Parks windows on the perch and brings them back.
///
/// Parking tucks a window into a bottom corner of its display (see
/// `ParkGeometry`), or minimizes it if it won't move there. A window in a
/// tiled pair takes its partner with it, and the two come back together.
/// Every parked window's old frame is saved (`PerchStore`), so nothing is
/// stranded: Flock restores them all on quit, and on the next launch after
/// a crash.
///
/// A parked window also comes back by itself when you:
/// - focus it some other way (Cmd-Tab, the Dock, the Window menu);
/// - move it back on screen yourself, or unminimize a minimized one.
@MainActor
final class Parker {
    /// Right after parking, ignore focus landing on the parked window: its
    /// app can report it focused for a moment before focus moves on.
    private static let focusGrace: TimeInterval = 1.0
    /// How long to wait before acting on focus landing on a parked window,
    /// to see whether it was you or macOS.
    private static let focusSettle: TimeInterval = 0.2
    /// Focus that lands on a parked window this soon after an app quit or
    /// hid, or a window closed or minimized, is macOS passing focus along,
    /// not you asking for the window.
    private static let incidentalWindow: TimeInterval = 0.8
    /// A parked window counts as back on screen once this much of it shows.
    private static let backOnScreen = 0.25
    /// A window counts as tucked away while less than this much shows.
    private static let hiddenEnough = 0.1
    /// After displays change, macOS may shove off-screen windows back into
    /// view. For this long, that re-parks them instead of unparking them.
    private static let screenChangeGrace: TimeInterval = 3.0

    let store: PerchStore
    private let tracker: WindowTracker
    private var parkedAt: [CGWindowID: Date] = [:]
    private var lastScreenChange = Date.distantPast
    private var lastIncidental = Date.distantPast
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    init(store: PerchStore, tracker: WindowTracker) {
        self.store = store
        self.tracker = tracker
    }

    // MARK: Lifecycle

    /// Call after the tracker has started. Anything still parked from the
    /// last run (Flock crashed, or quit without the chance to restore) comes
    /// back now, or as soon as its window turns up.
    func start() {
        // Drop windows that are gone: their app quit, or the ID now belongs
        // to some other app's window. Corner-parked ones become rescues, in
        // case their app reopens them where they were left.
        let owners = Self.windowOwners()
        for item in store.items {
            for parked in item.windows where owners[parked.windowID] != parked.pid || !Self.isRunning(parked) {
                Log.perch.notice("\(parked.appName, privacy: .public) window parked in an earlier run is gone")
                store.addRescue(for: parked, parkedSize: parked.frame.size)
                store.forget(windowID: parked.windowID)
            }
        }
        for item in store.items {
            for parked in item.windows {
                if let window = tracker.windows[parked.windowID] { windowAdded(window) }
            }
        }

        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { parker in
            parker.screensChanged()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification] {
            observe(workspace, name) { parker in parker.lastIncidental = Date() }
        }
    }

    func stop() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         _ handler: @escaping @MainActor (Parker) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { handler(self) }
            }
        }
        tokens.append((center, token))
    }

    /// The window's app is still the one that owned it: process IDs can be
    /// reused, so check the bundle ID too.
    private static func isRunning(_ parked: ParkedWindow) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: parked.pid), !app.isTerminated else { return false }
        return app.bundleIdentifier == parked.bundleID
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

    // MARK: Parking

    /// Parks the window you're in (and its pair partner, if it's tiled).
    func parkFrontmost() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let focused = AXElement.application(pid: app.processIdentifier).focusedWindow,
              let id = focused.windowID else {
            Log.perch.info("Nothing to park: no focused window")
            return
        }
        park(id)
    }

    func park(_ id: CGWindowID) {
        guard let window = tracker.refresh(id), !store.isParked(id) else { return }
        guard !window.element.isFullScreen else {
            Log.perch.notice("Can't park \(window.label, privacy: .public): it's full screen")
            return
        }

        // A tiled pair parks as one item, left window first.
        var members = [window]
        if let pair = tracker.pairs.first(where: { $0.left == id || $0.right == id }),
           let partnerID = pair.partner(of: id), !store.isParked(partnerID),
           let partner = tracker.refresh(partnerID), !partner.element.isFullScreen {
            members = pair.left == id ? [window, partner] : [partner, window]
        }

        // Save the frames before moving anything, so a crash mid-park still
        // leaves a record to restore from.
        let now = Date()
        let provisional = PerchItem(windows: members.map { Self.record($0, .corner) }, focusID: id)
        for member in members { parkedAt[member.id] = now }
        store.add(provisional)

        let displays = ScreenGeometry.displayFramesInAXSpace()
        let parked = members.compactMap { hide($0, displays: displays) }
        guard !parked.isEmpty else {
            for member in members { parkedAt[member.id] = nil }
            store.remove(provisional.id)
            return
        }
        for member in members where !parked.contains(where: { $0.windowID == member.id }) {
            parkedAt[member.id] = nil
        }
        let focusID = parked.contains { $0.windowID == id } ? id : parked[0].windowID
        store.replace(PerchItem(id: provisional.id, windows: parked, focusID: focusID))
        Log.perch.notice("parked \(members.map(\.label).joined(separator: " + "), privacy: .public)")
        focusNext(skipping: Set(parked.map(\.windowID)))
    }

    private static func record(_ window: TrackedWindow, _ method: ParkMethod) -> ParkedWindow {
        ParkedWindow(windowID: window.id, pid: window.pid, bundleID: window.bundleID,
                     appName: window.appName, title: window.title,
                     frame: window.frame, method: method)
    }

    /// Moves one window out of sight. Returns what's needed to restore it,
    /// or nil if it couldn't be hidden at all.
    private func hide(_ window: TrackedWindow, displays: [CGRect]) -> ParkedWindow? {
        // Already minimized: it's out of sight; bring it back the same way.
        if window.isMinimized { return Self.record(window, .minimize) }

        if tuckIntoCorner(window, displays: displays) { return Self.record(window, .corner) }
        // It didn't go (or macOS kept too much of it on screen): put it back
        // where it was, and minimize it instead.
        window.element.setPosition(window.frame.origin)
        Log.perch.info("\(window.label, privacy: .public) wouldn't move to a corner; minimizing")
        if window.element.set(kAXMinimizedAttribute, kCFBooleanTrue) == .success {
            return Self.record(window, .minimize)
        }
        Log.perch.notice("Couldn't park \(window.label, privacy: .public)")
        return nil
    }

    /// Tries each bottom corner of the window's display, best first, until
    /// one leaves almost none of it showing.
    private func tuckIntoCorner(_ window: TrackedWindow, displays: [CGRect]) -> Bool {
        let frame = window.element.frame ?? window.frame
        guard let display = ParkGeometry.display(for: frame, displays: displays) else { return false }
        let origins = ParkGeometry.cornerOrigins(size: frame.size, display: display,
                                                 otherDisplays: displays.filter { $0 != display })
        for origin in origins {
            guard window.element.setPosition(origin) == .success, let moved = window.element.frame else { continue }
            if ParkGeometry.visibleFraction(of: moved, displays: displays) < Self.hiddenEnough { return true }
        }
        return false
    }

    /// Gives focus to the most recent window that's still in view, so you're
    /// never left typing into a window you can't see. With none, Finder (the
    /// desktop) takes focus.
    private func focusNext(skipping parked: Set<CGWindowID>) {
        let onScreen = WindowTracker.onScreenWindowIDs()
        let next = tracker.orderedWindows.first {
            !parked.contains($0.id) && !store.isParked($0.id) && $0.isVisible && onScreen.contains($0.id)
        }
        WindowActivator.cancelPending()
        if let next {
            WindowActivator.activate(next)
            tracker.noteActivated(next.id)
        } else if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            finder.activate()
            // activate() alone can be ignored when Flock isn't frontmost.
            AXElement.application(pid: finder.processIdentifier).set(kAXFrontmostAttribute, kCFBooleanTrue)
        }
    }

    // MARK: Restoring

    /// Puts an item's windows back where they were. A window that can't be
    /// put back (its app isn't answering) stays on the perch, so you can try
    /// again; one that's gone for good is dropped.
    /// - Parameters:
    ///   - focus: which window of a pair should end up focused (default:
    ///     the one that was focused when it was parked).
    ///   - activate: false to put them back without bringing them forward
    ///     (on quit, or after a crash).
    func restore(_ item: PerchItem, focus: CGWindowID? = nil, activate: Bool = true) {
        let visible = ScreenGeometry.visibleFramesInAXSpace()
        var restored: [TrackedWindow] = []
        var owners: [CGWindowID: Int32]?
        for parked in item.windows {
            if let window = putBack(parked, visibleFrames: visible) {
                // Move notifications arrive later, on the main run loop, and
                // by then the window is no longer parked: they're ignored.
                store.forget(windowID: parked.windowID)
                restored.append(window)
                continue
            }
            if owners == nil { owners = Self.windowOwners() }
            if owners?[parked.windowID] != parked.pid {
                Log.perch.notice("\(parked.appName, privacy: .public) window is gone; dropping it from the perch")
                parkedAt[parked.windowID] = nil
                store.forget(windowID: parked.windowID)
            } else {
                Log.perch.notice("Couldn't bring back \(parked.appName, privacy: .public) window; it stays parked")
            }
        }
        Log.perch.notice("restored \(restored.map(\.label).joined(separator: " + "), privacy: .public)")
        guard activate, !restored.isEmpty else { return }

        WindowActivator.cancelPending()
        let focusID = focus ?? item.focusID
        let focusWindow = restored.first { $0.id == focusID } ?? restored[0]
        if let partner = restored.first(where: { $0.id != focusWindow.id }) {
            WindowActivator.activatePair(focus: focusWindow, partner: partner)
            tracker.noteActivated(partner.id)
        } else {
            WindowActivator.activate(focusWindow)
        }
        tracker.noteActivated(focusWindow.id)
    }

    /// Moves (or unminimizes) one window back. Returns it with its frame
    /// re-read, or nil if it isn't tracked or didn't come back.
    private func putBack(_ parked: ParkedWindow, visibleFrames: [CGRect]) -> TrackedWindow? {
        guard let window = tracker.windows[parked.windowID] else { return nil }
        switch parked.method {
        case .corner:
            let target = ParkGeometry.restoreFrame(saved: parked.frame, visibleFrames: visibleFrames)
            guard window.element.setFrame(target) == .success,
                  let frame = window.element.frame,
                  ParkGeometry.visibleFraction(of: frame, displays: visibleFrames) > 0.5 else { return nil }
        case .minimize:
            guard window.element.set(kAXMinimizedAttribute, kCFBooleanFalse) == .success else { return nil }
        }
        parkedAt[parked.windowID] = nil
        return tracker.refresh(window.id)
    }

    /// Restores the item a window belongs to.
    func restore(windowID: CGWindowID) {
        if let item = store.item(containing: windowID) { restore(item, focus: windowID) }
    }

    /// Puts every parked window back.
    func restoreAll(activate: Bool = false) {
        for item in store.items { restore(item, activate: activate) }
    }

    // MARK: Tracker events

    func windowRemoved(_ window: TrackedWindow) {
        lastIncidental = Date()
        parkedAt[window.id] = nil
        guard let parked = store.item(containing: window.id)?.windows.first(where: { $0.windowID == window.id })
        else { return }
        // Its app may reopen it later where it was left, in the corner.
        store.addRescue(for: parked, parkedSize: parked.frame.size)
        store.forget(windowID: window.id)
    }

    /// A window seen for the first time this run:
    /// - if it's parked, it's left over from the last run: put it back
    ///   where it was. (Its pair partner, if any, stays on the perch until
    ///   it turns up too.)
    /// - if it's tucked into a corner and its app had a parked window go
    ///   away, its app reopened that window where it was left: rescue it.
    func windowAdded(_ window: TrackedWindow) {
        if let item = store.item(containing: window.id) {
            guard parkedAt[window.id] == nil,
                  let parked = item.windows.first(where: { $0.windowID == window.id }),
                  parked.pid == window.pid else { return }
            Log.perch.notice("restoring \(window.label, privacy: .public), parked in an earlier run")
            if putBack(parked, visibleFrames: ScreenGeometry.visibleFramesInAXSpace()) != nil {
                store.forget(windowID: window.id)
            }
            return
        }

        guard let bundleID = window.bundleID, store.hasRescues(for: bundleID), !window.isMinimized,
              ParkGeometry.visibleFraction(of: window.frame, displays: ScreenGeometry.displayFramesInAXSpace())
                < Self.hiddenEnough,
              let rescue = store.takeRescue(bundleID: bundleID, size: window.frame.size, title: window.title)
        else { return }
        Log.perch.notice("\(window.label, privacy: .public) reopened in a corner; moving it back")
        let target = ParkGeometry.restoreFrame(saved: rescue.savedFrame,
                                               visibleFrames: ScreenGeometry.visibleFramesInAXSpace())
        window.element.setFrame(target)
        _ = tracker.refresh(window.id)
    }

    func windowMoved(_ window: TrackedWindow) {
        guard let item = store.item(containing: window.id),
              item.windows.first(where: { $0.windowID == window.id })?.method == .corner else { return }
        let displays = ScreenGeometry.displayFramesInAXSpace()
        guard ParkGeometry.visibleFraction(of: window.frame, displays: displays) > Self.backOnScreen else { return }

        if Date().timeIntervalSince(lastScreenChange) < Self.screenChangeGrace {
            // macOS moved it into view because the displays changed.
            repark(window, displays: displays)
        } else {
            // You dragged it back (or used Mission Control): it's unparked
            // where you put it.
            Log.perch.notice("\(window.label, privacy: .public) was moved back on screen; unparked")
            store.forget(windowID: window.id)
            parkedAt[window.id] = nil
        }
    }

    func windowMinimizedChanged(_ window: TrackedWindow) {
        if window.isMinimized { lastIncidental = Date() }
        guard !window.isMinimized, let item = store.item(containing: window.id),
              item.windows.first(where: { $0.windowID == window.id })?.method == .minimize else { return }
        // Unminimized from the Dock: it's back.
        Log.perch.notice("\(window.label, privacy: .public) was unminimized; unparked")
        store.forget(windowID: window.id)
        parkedAt[window.id] = nil
    }

    func windowTitleChanged(_ window: TrackedWindow) {
        if store.isParked(window.id) { store.updateTitle(window.title, windowID: window.id) }
    }

    /// You focused a parked window some other way (Cmd-Tab, the Dock):
    /// bring it, and its pair partner, back.
    ///
    /// But macOS also hands focus to a parked window by itself: when the app
    /// in front quits or hides, or its last window closes or minimizes, the
    /// next app comes forward with its focused window, parked or not. Then
    /// focus moves on to a window you can see instead.
    func windowFocused(_ window: TrackedWindow) {
        guard store.isParked(window.id) else { return }
        if let at = parkedAt[window.id], Date().timeIntervalSince(at) < Self.focusGrace { return }
        let id = window.id, pid = window.pid
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.focusSettle) { [weak self] in
            guard let self, self.store.isParked(id) else { return }
            if Date().timeIntervalSince(self.lastIncidental) < Self.incidentalWindow {
                Log.perch.info("focus passed to a parked window by macOS; moving on")
                self.focusNext(skipping: [])
                return
            }
            // Still the window you're in?
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  AXElement.application(pid: pid).focusedWindow?.windowID == id else { return }
            Log.perch.notice("\(window.label, privacy: .public) was focused; restoring")
            self.restore(windowID: id)
        }
    }

    // MARK: Displays

    private func screensChanged() {
        lastScreenChange = Date()
        // Let macOS finish rearranging, then make sure every parked window
        // is still tucked into a corner of a display that exists.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.lastScreenChange = Date()
            let displays = ScreenGeometry.displayFramesInAXSpace()
            for item in self.store.items {
                for parked in item.windows where parked.method == .corner {
                    if let window = self.tracker.refresh(parked.windowID) { self.repark(window, displays: displays) }
                }
            }
        }
    }

    /// Tucks a corner-parked window away again. If no corner works any more
    /// (the displays changed), it's minimized instead.
    private func repark(_ window: TrackedWindow, displays: [CGRect]) {
        if let frame = window.element.frame,
           ParkGeometry.visibleFraction(of: frame, displays: displays) < Self.hiddenEnough { return }
        if tuckIntoCorner(window, displays: displays) { return }
        Log.perch.info("\(window.label, privacy: .public) won't stay in a corner; minimizing")
        if window.element.set(kAXMinimizedAttribute, kCFBooleanTrue) == .success {
            store.updateMethod(.minimize, windowID: window.id)
        }
    }
}
