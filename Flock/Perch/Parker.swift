import AppKit
import ApplicationServices

// SkyLight, read-only: which Spaces windows are on. Public API can't tell a
// window on another desktop from an app's invisible helper windows. AltTab
// and yabai use these too; neither needs SIP turned off.
@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ connection: Int32, _ mask: Int32, _ windows: CFArray) -> Unmanaged<CFArray>?

/// Parks windows on the perch and brings them back.
///
/// Parking tucks a window into a bottom corner of its display (see
/// `ParkGeometry`), or minimizes it if it won't move there. A window in a
/// tiled pair takes its partner with it, and the two come back together.
/// Every parked window's old frame is saved (`PerchStore`), so nothing is
/// stranded: Flock restores them all on quit, and on the next launch after
/// a crash.
///
/// A window in a corner is still on the desktop, so Mission Control would
/// make room for it, shrinking everything else. So an app whose windows
/// are all parked is also hidden, as with Cmd-H (a hidden app's windows
/// aren't shown there), and bringing a window back unhides it. A parked
/// window whose app still has others open is minimized instead, out of
/// sight (`ParkMethod.tucked`, `minimizeUnseen`).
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
    /// When an app Flock hid is unhidden, macOS pulls its parked windows
    /// back into view. For this long afterwards, that's handled as such
    /// (see `windowMoved`) rather than as you dragging them out.
    private static let unhideGrace: TimeInterval = 1.0

    let store: PerchStore
    private let tracker: WindowTracker
    private var parkedAt: [CGWindowID: Date] = [:]
    private var lastScreenChange = Date.distantPast
    private var lastIncidental = Date.distantPast
    /// Apps Flock hid because all their windows were parked.
    private var hiddenByFlock: Set<pid_t> = []
    /// Apps Flock is unhiding itself, to bring one window back.
    private var unhidingForRestore: Set<pid_t> = []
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

        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { parker, _ in
            parker.screensChanged()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification] {
            observe(workspace, name) { parker, _ in parker.lastIncidental = Date() }
        }
        observe(workspace, NSWorkspace.didUnhideApplicationNotification) { parker, note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            // Its windows' moves can come before or after this; give them
            // a moment either way.
            let pid = app.processIdentifier
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.unhideGrace) { [weak parker] in
                guard let parker, NSRunningApplication(processIdentifier: pid)?.isHidden != true else { return }
                parker.hiddenByFlock.remove(pid)
                parker.unhidingForRestore.remove(pid)
            }
        }
    }

    func stop() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         _ handler: @escaping @MainActor (Parker, Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if let self { handler(self, note) }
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

    /// Every app's ordinary windows on any Space (normal level, a real
    /// size, on a desktop), by owner. Catches windows the tracker hasn't
    /// seen, and leaves out the invisible helper windows most apps keep,
    /// which aren't on any Space. Nil if SkyLight won't say.
    private static func windowsOnSpacesByOwner() -> [pid_t: [CGWindowID]]? {
        guard let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let connection = CGSMainConnectionID()
        var owners: [pid_t: [CGWindowID]] = [:]
        for entry in info {
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  entry[kCGWindowLayer as String] as? Int == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 100, rect.height >= 100 else { continue }
            guard let spaces = CGSCopySpacesForWindows(connection, 7, [id] as CFArray)?
                .takeRetainedValue() as? [Any] else { return nil }
            if !spaces.isEmpty { owners[pid, default: []].append(id) }
        }
        return owners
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

        // Keep them out of Mission Control. An app whose windows will all
        // be parked is hidden; a window whose app keeps others open is
        // minimized instead, with its app hidden for that moment.
        let everywhere = Self.windowsOnSpacesByOwner()
        let pids = Set(members.map(\.pid))
        let hideApps = pids.filter { allParked($0, everywhere: everywhere) && !Self.isFinder($0) }
        let displays = ScreenGeometry.displayFramesInAXSpace()
        var tuck: [TrackedWindow] = []
        let parked = members.compactMap { member -> ParkedWindow? in
            if !member.isMinimized, !hideApps.contains(member.pid) {
                tuck.append(member)
                return Self.record(member, .tucked)
            }
            return hide(member, displays: displays)
        }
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
        for pid in hideApps { hideForParking(pid) }
        let skipping = Set(parked.map(\.windowID))
        if tuck.isEmpty {
            focusNext(skipping: skipping)
        } else {
            // Hiding an app moves focus on, so focus the next window after
            // it's shown again. Pick it now, while its windows are in view.
            let next = nextWindow(skipping: skipping)
            minimizeUnseen(tuck) { [weak self] in self?.focus(next) }
        }
    }

    /// Whether every window the app has on any Space is parked: not just
    /// the ones Flock tracks (apps only report the current Space's), so a
    /// window on another desktop never vanishes with it.
    private func allParked(_ pid: pid_t, everywhere: [pid_t: [CGWindowID]]?) -> Bool {
        let windows = everywhere.map { $0[pid] ?? [] }
            ?? tracker.windows.values.filter { $0.pid == pid }.map(\.id)
        return !windows.isEmpty && windows.allSatisfy { store.isParked($0) }
    }

    /// Finder is never hidden for good: it's the desktop, and focus falls
    /// back to it.
    private static func isFinder(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder"
    }

    /// Hides an app whose windows are all parked, as with Cmd-H.
    private func hideForParking(_ pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isHidden else { return }
        Log.perch.info("hiding \(app.localizedName ?? "app", privacy: .public): all its windows are parked")
        // (hide() can report false and hide anyway: it's asynchronous.)
        app.hide()
        hiddenByFlock.insert(pid)
    }

    // MARK: Minimizing unseen

    /// How long to wait for an app to hide, or a window to minimize.
    private static let unseenTimeout: TimeInterval = 0.3

    private struct UnseenJob {
        let pid: pid_t
        let windows: [TrackedWindow]
        let done: () -> Void
    }

    private var unseenQueue: [UnseenJob] = []
    private var minimizingUnseen = false

    /// Minimizes windows without the Dock's animation, which would fight
    /// with the paper flying to the perch: each app is hidden for a moment
    /// (a few hundredths of a second), the windows are minimized while no
    /// one can see them, and the app is shown again. Calls `done` after.
    ///
    /// A window that won't minimize that way is tucked into a corner
    /// instead (see `hide`).
    private func minimizeUnseen(_ windows: [TrackedWindow], then done: @escaping () -> Void) {
        let byApp = Dictionary(grouping: windows, by: \.pid)
        for (index, (pid, windows)) in byApp.enumerated() {
            unseenQueue.append(UnseenJob(pid: pid, windows: windows, done: index == byApp.count - 1 ? done : {}))
        }
        runUnseenQueue()
    }

    /// One app at a time, so one app showing again can't catch another's
    /// windows mid-minimize.
    private func runUnseenQueue() {
        guard !minimizingUnseen, !unseenQueue.isEmpty else { return }
        minimizingUnseen = true
        let job = unseenQueue.removeFirst()
        minimizeWithAppHidden(job) { [weak self] in
            job.done()
            guard let self else { return }
            minimizingUnseen = false
            runUnseenQueue()
        }
    }

    private func minimizeWithAppHidden(_ job: UnseenJob, completion: @escaping () -> Void) {
        let pid = job.pid
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, !app.isHidden else {
            fallBack(job.windows)
            completion()
            return
        }
        // Showing the app again pulls any corner-parked windows it has into
        // view; this has `windowMoved` tuck them away again.
        hiddenByFlock.insert(pid)
        unhidingForRestore.insert(pid)
        app.hide()
        Self.poll(Self.unseenTimeout, { NSRunningApplication(processIdentifier: pid)?.isHidden == true }) {
            [weak self] hidden in
            guard let self else { return }
            guard hidden else {
                Log.perch.info("\(app.localizedName ?? "app", privacy: .public) wouldn't hide; tucking into a corner")
                app.unhide()
                forgetHiding(pid)
                fallBack(job.windows)
                completion()
                return
            }
            let asked = job.windows.filter {
                self.store.isParked($0.id) && $0.element.set(kAXMinimizedAttribute, kCFBooleanTrue) == .success
            }
            Self.poll(Self.unseenTimeout, { asked.allSatisfy(\.element.isMinimized) }) { [weak self] _ in
                guard let self else { return }
                app.unhide()
                fallBack(job.windows.filter { self.store.isParked($0.id) && !$0.element.isMinimized })
                completion()
            }
        }
    }

    /// Parks windows that wouldn't minimize unseen the usual way instead.
    private func fallBack(_ windows: [TrackedWindow]) {
        let displays = ScreenGeometry.displayFramesInAXSpace()
        for window in windows where store.isParked(window.id) {
            if let parked = hide(window, displays: displays) {
                store.updateMethod(parked.method, windowID: window.id)
            }
        }
    }

    /// Clears an app Flock meant to hide but didn't, once any late
    /// hide-and-show has passed.
    private func forgetHiding(_ pid: pid_t) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.unhideGrace) { [weak self] in
            guard let self, NSRunningApplication(processIdentifier: pid)?.isHidden != true else { return }
            hiddenByFlock.remove(pid)
            unhidingForRestore.remove(pid)
        }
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
        focus(nextWindow(skipping: parked))
    }

    /// The most recent window still in view.
    private func nextWindow(skipping parked: Set<CGWindowID>) -> TrackedWindow? {
        let onScreen = WindowTracker.onScreenWindowIDs()
        return tracker.orderedWindows.first {
            !parked.contains($0.id) && !store.isParked($0.id) && $0.isVisible && onScreen.contains($0.id)
        }
    }

    /// Focuses `next`, or Finder (the desktop) if there's none.
    private func focus(_ next: TrackedWindow?) {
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
                headStarts.remove(parked.windowID)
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
        let app = NSRunningApplication(processIdentifier: window.pid)
        // Hidden because all its windows were parked: it's shown again once
        // this one is back. Say so first: bringing the window back can
        // unhide the app by itself, and its other windows with it.
        let hidden = app?.isHidden == true || hiddenByFlock.contains(window.pid)
        if hidden { unhidingForRestore.insert(window.pid) }
        switch parked.method {
        case .tucked:
            // It comes back out of the Dock to where it was minimized: its
            // old frame. Only move it if that's no longer on screen.
            guard window.element.set(kAXMinimizedAttribute, kCFBooleanFalse) == .success else { return nil }
            let target = ParkGeometry.restoreFrame(saved: parked.frame, visibleFrames: visibleFrames)
            if target != parked.frame { window.element.setFrame(target) }
        case .corner:
            let target = ParkGeometry.restoreFrame(saved: parked.frame, visibleFrames: visibleFrames)
            guard window.element.setFrame(target) == .success,
                  let frame = window.element.frame,
                  ParkGeometry.visibleFraction(of: frame, displays: visibleFrames) > 0.5 else { return nil }
        case .minimize:
            guard window.element.set(kAXMinimizedAttribute, kCFBooleanFalse) == .success else { return nil }
        }
        if let app, app.isHidden { app.unhide() }
        parkedAt[parked.windowID] = nil
        return tracker.refresh(window.id)
    }

    /// Gets an item's minimized windows ready to come back from the perch
    /// the way corner-parked ones do, under paper flying from the crane.
    /// Unminimizing always plays the Dock's animation, so each is first
    /// moved (while still in the Dock) to a corner: the animation then
    /// heads off the edge of the screen, mostly out of sight.
    func unminimizeIntoCorner(_ item: PerchItem) {
        let displays = ScreenGeometry.displayFramesInAXSpace()
        for parked in item.windows where parked.method == .tucked {
            guard let window = tracker.windows[parked.windowID],
                  let display = ParkGeometry.display(for: parked.frame, displays: displays),
                  let corner = ParkGeometry.cornerOrigins(size: parked.frame.size, display: display,
                                                          otherDisplays: displays.filter { $0 != display }).first,
                  window.element.setPosition(corner) == .success else { continue }
            // It shows its app, if Flock hid it: its other parked windows
            // are pulled into view, and go back to their corners.
            if NSRunningApplication(processIdentifier: parked.pid)?.isHidden == true || hiddenByFlock.contains(parked.pid) {
                unhidingForRestore.insert(parked.pid)
            }
            guard window.element.set(kAXMinimizedAttribute, kCFBooleanFalse) == .success else {
                window.element.setPosition(parked.frame.origin)
                continue
            }
            store.updateMethod(.corner, windowID: parked.windowID)
        }
    }

    // MARK: Head start

    /// Coming out of the Dock takes macOS most of a second, so the perch
    /// starts it when you rest the pointer on a crane: by the time you
    /// click, the window is waiting in its corner. If you don't click, it
    /// goes back into the Dock, out of sight.
    private static let outOfDockTimeout: TimeInterval = 1.0
    private var headStarts: Set<CGWindowID> = []

    /// Starts bringing an item's minimized windows out into their corners.
    func startBringingOut(_ item: PerchItem) {
        let tucked = item.windows.filter { $0.method == .tucked }.map(\.windowID)
        guard !tucked.isEmpty else { return }
        unminimizeIntoCorner(item)
        for id in tucked where store.item(containing: id)?.windows.first(where: { $0.windowID == id })?.method == .corner {
            headStarts.insert(id)
        }
    }

    /// Calls `then` once every window of these items is out of the Dock
    /// (or after a second, whatever happens).
    func whenOutOfDock(_ items: [PerchItem], then done: @escaping () -> Void) {
        let elements = items.flatMap(\.windows).filter { $0.method == .corner }
            .compactMap { tracker.windows[$0.windowID]?.element }
        Self.poll(Self.outOfDockTimeout, { elements.allSatisfy { !$0.isMinimized } }) { _ in done() }
    }

    /// Puts windows given a head start back into the Dock, unseen: you
    /// didn't click their crane after all.
    func cancelHeadStart(_ item: PerchItem) {
        let ids = item.windows.map(\.windowID).filter { headStarts.contains($0) }
        headStarts.subtract(ids)
        let windows = ids.compactMap { id -> (ParkedWindow, TrackedWindow)? in
            guard let parked = store.item(containing: id)?.windows.first(where: { $0.windowID == id }),
                  parked.method == .corner, let window = tracker.windows[id] else { return nil }
            return (parked, window)
        }
        guard !windows.isEmpty else { return }
        // Wait until it's all the way out: it can't go back mid-animation.
        whenOutOfDock([item]) { [weak self] in
            guard let self else { return }
            let everywhere = Self.windowsOnSpacesByOwner()
            var tuck: [TrackedWindow] = []
            for pid in Set(windows.map(\.0.pid)) {
                let mine = windows.filter { $0.0.pid == pid && self.store.isParked($0.0.windowID) }
                if allParked(pid, everywhere: everywhere), !Self.isFinder(pid) {
                    // Its app showed when it came out; hide it again instead.
                    hideForParking(pid)
                } else {
                    for (parked, window) in mine {
                        store.updateMethod(.tucked, windowID: parked.windowID)
                        tuck.append(window)
                    }
                }
            }
            guard !tuck.isEmpty else { return }
            // Hiding the app moves focus, so put it back after.
            let front = NSWorkspace.shared.frontmostApplication.flatMap {
                AXElement.application(pid: $0.processIdentifier).focusedWindow?.windowID
            }.flatMap { self.tracker.windows[$0] }
            minimizeUnseen(tuck) { [weak self] in
                guard let self else { return }
                // Minimized in the corner; it should come out of the Dock
                // to where it was, if it comes back that way.
                for (parked, window) in windows where window.element.isMinimized {
                    window.element.setPosition(parked.frame.origin)
                }
                if let front, !store.isParked(front.id) { WindowActivator.activate(front) }
            }
        }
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
        } else if hiddenByFlock.contains(window.pid) {
            // An app Flock hid was unhidden (nothing else moves a hidden
            // app's windows), and macOS pulled every one of its parked
            // windows into view. If you switched to the app, the window you
            // went to (or its only parked one) comes back where it was. Any
            // others, or all of them when Flock unhid it to bring back one
            // window, go back to the corner.
            let parkedHere = store.items.flatMap(\.windows).filter { $0.pid == window.pid }.count
            let focused = AXElement.application(pid: window.pid).focusedWindow?.windowID == window.id
            if !unhidingForRestore.contains(window.pid), focused || parkedHere == 1 {
                Log.perch.notice("\(window.label, privacy: .public) came into view as its app unhid; restoring")
                restore(windowID: window.id)
            } else {
                Log.perch.info("\(window.label, privacy: .public) pulled into view as its app unhid; re-parking")
                repark(window, displays: displays)
            }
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
        guard !window.isMinimized,
              let method = store.item(containing: window.id)?.windows
                .first(where: { $0.windowID == window.id })?.method else { return }
        switch method {
        case .minimize:
            // Unminimized from the Dock: it's back.
            Log.perch.notice("\(window.label, privacy: .public) was unminimized; unparked")
            store.forget(windowID: window.id)
            parkedAt[window.id] = nil
        case .tucked:
            // Unminimized from the Dock: it's back where it was. Bring its
            // pair partner back too, and focus it.
            Log.perch.notice("\(window.label, privacy: .public) was unminimized; restoring")
            restore(windowID: window.id)
        case .corner:
            break
        }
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
            // Coming out of the Dock ahead of a click can focus it too.
            if self.headStarts.contains(id) || Date().timeIntervalSince(self.lastIncidental) < Self.incidentalWindow {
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
