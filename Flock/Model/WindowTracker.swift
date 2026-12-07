import AppKit
import ApplicationServices

/// Keeps the list of windows across all regular apps, in most-recently-used
/// order, and re-detects tiled pairs whenever window geometry settles.
///
/// Everything is event-driven:
/// - NSWorkspace notifications for app launch, quit, activate, hide, unhide
///   and Space changes;
/// - one AXObserver per app (via AXObserverHub) for window-level changes.
/// The only timers are one-shot: the pair-check debounce and a short retry
/// for apps that aren't ready to be observed right after they launch.
@MainActor
final class WindowTracker {
    /// Wait this long after the last move/resize before checking pairs.
    /// Drags fire dozens of events a second; this coalesces them.
    private static let pairCheckDebounce: TimeInterval = 0.15

    private let hub = AXObserverHub()
    private(set) var windows: [CGWindowID: TrackedWindow] = [:]
    /// Window IDs, most recently used first.
    private(set) var mruOrder: [CGWindowID] = []
    /// The pairs found by the last check.
    private(set) var pairs: [WindowPair] = []
    /// Called when a window closes or its app quits.
    var onWindowRemoved: ((TrackedWindow) -> Void)?
    /// Called when a window is first seen (at launch, on creation, or when
    /// it turns up on a rescan).
    var onWindowAdded: ((TrackedWindow) -> Void)?
    /// Called after a window moves or resizes, with its new frame stored.
    var onWindowMoved: ((TrackedWindow) -> Void)?
    /// Called when a window is minimized or unminimized.
    var onWindowMinimizedChanged: ((TrackedWindow) -> Void)?
    var onWindowTitleChanged: ((TrackedWindow) -> Void)?
    /// Called when you focus a window yourself: by activating its app or
    /// focusing it inside the frontmost app. Not for Flock's own switches.
    var onWindowFocused: ((TrackedWindow) -> Void)?

    private var workspaceTokens: [NSObjectProtocol] = []
    private var screenToken: NSObjectProtocol?
    private var unlockToken: NSObjectProtocol?
    private var pairCheck: DispatchWorkItem?

    #if DEBUG
    /// Debug builds only: launched with FLOCK_SCREENSHOT_MODE=1 in the
    /// environment, Flock ignores every window that was already open when it
    /// started, so the switcher and perch show only windows opened afterwards.
    /// That's how the README screenshots are taken without real window titles.
    /// FLOCK_SCREENSHOT_KEEP_APPS (comma-separated bundle IDs) exempts some
    /// apps' open windows, for perching them where only their cranes show.
    private let ignoredWindows: Set<CGWindowID> = {
        let env = ProcessInfo.processInfo.environment
        guard env["FLOCK_SCREENSHOT_MODE"] == "1" else { return [] }
        let kept = Set((env["FLOCK_SCREENSHOT_KEEP_APPS"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        let info = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(info.compactMap { entry -> CGWindowID? in
            if let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
               let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
               kept.contains(bundleID) { return nil }
            return entry[kCGWindowNumber as String] as? CGWindowID
        })
    }()
    #endif

    // MARK: Lifecycle

    func start() {
        hub.handler = { [weak self] pid, notification, element in
            self?.handle(notification, element: element, pid: pid)
        }

        let center = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ body: @escaping (NSRunningApplication) -> Void) {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                MainActor.assumeIsolated { body(app) }
            })
        }
        on(NSWorkspace.didLaunchApplicationNotification) { [weak self] in self?.addApp($0) }
        on(NSWorkspace.didTerminateApplicationNotification) { [weak self] in self?.removeApp(pid: $0.processIdentifier) }
        on(NSWorkspace.didActivateApplicationNotification) { [weak self] in self?.appActivated($0, notify: true) }
        on(NSWorkspace.didHideApplicationNotification) { [weak self] in self?.setHidden(true, pid: $0.processIdentifier) }
        on(NSWorkspace.didUnhideApplicationNotification) { [weak self] in self?.setHidden(false, pid: $0.processIdentifier) }

        // Most apps only report windows on the current Space, so rescan on switch.
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rescanAll() }
        })

        // While the screen is locked or asleep, apps report no windows over
        // AX, so anything that changed meanwhile (or everything, if Flock
        // launched while locked) is missing. Rescan once things are back.
        for name in [NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rescanSoon() }
            })
        }
        unlockToken = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rescanSoon() }
        }

        // Displays added, removed or rearranged: pair geometry may change.
        screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePairCheck() }
        }

        for app in NSWorkspace.shared.runningApplications { addApp(app) }
        seedMRUFromStackingOrder()
        schedulePairCheck()
    }

    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens.forEach(center.removeObserver)
        workspaceTokens.removeAll()
        if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
        screenToken = nil
        if let unlockToken { DistributedNotificationCenter.default().removeObserver(unlockToken) }
        unlockToken = nil
        pairCheck?.cancel()
        hub.stopAll()
        windows.removeAll()
        mruOrder.removeAll()
        pairs.removeAll()
    }

    /// Windows in most-recently-used order.
    var orderedWindows: [TrackedWindow] {
        mruOrder.compactMap { windows[$0] }
    }

    // MARK: Apps

    /// Only apps that show in the Dock have switchable windows. Never Flock
    /// itself (its settings and tag windows aren't switch targets).
    private static func isTrackable(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular
            && app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }

    private func addApp(_ app: NSRunningApplication, attempt: Int = 0) {
        guard Self.isTrackable(app) else { return }
        let pid = app.processIdentifier

        if hub.observeApp(pid: pid) {
            scanWindows(of: app)
        } else if attempt < 5 {
            // Freshly launched apps often refuse AX for a moment. Retry a few
            // times, then give up (the app is probably not AX-capable).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard !app.isTerminated else { return }
                self?.addApp(app, attempt: attempt + 1)
            }
        } else {
            Log.tracker.info("Gave up observing \(app.localizedName ?? "?", privacy: .public) (pid \(pid))")
        }
    }

    private func removeApp(pid: pid_t) {
        hub.stopObserving(pid: pid)
        let gone = windows.values.filter { $0.pid == pid }.map(\.id)
        gone.forEach(removeWindow)
        schedulePairCheck()
    }

    /// Moves the app's focused window to the front of the MRU list.
    /// Returns true if that window is one we track.
    /// - Parameter notify: report the focus to `onWindowFocused` (false
    ///   when Flock is only checking, not reacting to an activation).
    @discardableResult
    private func appActivated(_ app: NSRunningApplication, notify: Bool = false) -> Bool {
        let axApp = AXElement.application(pid: app.processIdentifier)
        guard let focused = axApp.focusedWindow, let id = focused.windowID else { return false }
        if windows[id] == nil { addWindow(focused, app: app) }
        guard let window = windows[id] else { return false }
        touch(id)
        if notify { onWindowFocused?(window) }
        return true
    }

    private func setHidden(_ hidden: Bool, pid: pid_t) {
        for (id, window) in windows where window.pid == pid {
            windows[id]?.isAppHidden = hidden
        }
        schedulePairCheck()
    }

    private func rescanAll() {
        // Drop windows that closed while we weren't hearing about it. A dead
        // AX element reports itself invalid; one on another Space doesn't.
        for (id, window) in windows where !window.element.isAlive {
            removeWindow(id)
        }
        // addApp also retries observing apps that weren't ready before.
        for app in NSWorkspace.shared.runningApplications { addApp(app) }
        schedulePairCheck()
    }

    /// Rescans after a short pause: right at wake or unlock, apps may not
    /// be answering AX yet. One-shot, not a loop.
    private func rescanSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.rescanAll() }
    }

    // MARK: Windows

    private func scanWindows(of app: NSRunningApplication) {
        let axApp = AXElement.application(pid: app.processIdentifier)
        for window in axApp.windows {
            addWindow(window, app: app)
        }
    }

    /// Only real document-style windows: skips sheets, popovers, palettes,
    /// tooltips and other auxiliary windows. A minimized window reports
    /// itself as a dialog, so one already minimized when Flock starts (say,
    /// parked before a crash) would otherwise be missed.
    private static func isSwitchable(_ element: AXElement) -> Bool {
        guard element.role == kAXWindowRole else { return false }
        let subrole = element.subrole
        return subrole == kAXStandardWindowSubrole || (subrole == kAXDialogSubrole && element.isMinimized)
    }

    private func addWindow(_ element: AXElement, app: NSRunningApplication) {
        // Every path in (scan, creation, focus, activation) goes through here,
        // so the app check lives here too.
        guard Self.isTrackable(app), Self.isSwitchable(element),
              let id = element.windowID, windows[id] == nil else { return }
        #if DEBUG
        guard !ignoredWindows.contains(id) else { return }
        #endif
        // Never track a window we can't observe: without its destroyed and
        // moved notifications it would linger as a ghost card. This is a
        // no-op if the app is already observed, and a retry if it wasn't.
        guard hub.observeApp(pid: app.processIdentifier) else { return }

        windows[id] = TrackedWindow(
            id: id,
            element: element,
            pid: app.processIdentifier,
            appName: app.localizedName ?? "Unknown",
            bundleID: app.bundleIdentifier,
            title: element.title ?? "",
            frame: element.frame ?? .zero,
            isMinimized: element.isMinimized,
            isAppHidden: app.isHidden
        )
        // New windows go to the back of the MRU list until they're focused.
        mruOrder.append(id)
        hub.observeWindow(element, pid: app.processIdentifier)
        schedulePairCheck()
        if let window = windows[id] { onWindowAdded?(window) }
    }

    private func removeWindow(_ id: CGWindowID) {
        guard let window = windows.removeValue(forKey: id) else { return }
        mruOrder.removeAll { $0 == id }
        onWindowRemoved?(window)
    }

    /// Re-reads a window's frame and minimized state now, instead of waiting
    /// for its notifications (Flock just moved it and wants the result).
    @discardableResult
    func refresh(_ id: CGWindowID) -> TrackedWindow? {
        guard let window = windows[id] else { return nil }
        if let frame = window.element.frame { windows[id]?.frame = frame }
        windows[id]?.isMinimized = window.element.isMinimized
        schedulePairCheck()
        return windows[id]
    }

    /// Called after Flock activates a window, so MRU order is right even
    /// before the app's focus notification arrives.
    func noteActivated(_ id: CGWindowID) {
        touch(id)
    }

    /// Asks the frontmost app which window has focus and moves it to the
    /// front of the MRU list. Cheap (two AX calls); run when the switcher opens.
    /// Returns true if the frontmost window is tracked (and so is now first).
    @discardableResult
    func refreshFrontmost() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        return appActivated(app)
    }

    /// Moves a window to the front of the MRU list.
    private func touch(_ id: CGWindowID) {
        guard windows[id] != nil, mruOrder.first != id else { return }
        mruOrder.removeAll { $0 == id }
        mruOrder.insert(id, at: 0)
    }

    /// A destroyed element can no longer report its window ID, so look it up
    /// by element equality instead.
    private func trackedID(for element: AXElement, pid: pid_t) -> CGWindowID? {
        if let id = element.windowID, windows[id] != nil { return id }
        return windows.values.first { $0.pid == pid && $0.element == element }?.id
    }

    /// Seeds MRU order from the current front-to-back window stacking, so the
    /// list is sensible right after launch. Window numbers and owner PIDs from
    /// CGWindowList don't need Screen Recording (only window names do).
    private func seedMRUFromStackingOrder() {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return }
        let stacked = info.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
            .filter { windows[$0] != nil }
        let rest = mruOrder.filter { !stacked.contains($0) }
        mruOrder = stacked + rest
    }

    // MARK: AX notifications

    private func handle(_ notification: String, element: AXElement, pid: pid_t) {
        switch notification {
        case kAXWindowCreatedNotification:
            guard let app = NSRunningApplication(processIdentifier: pid) else { return }
            if Self.isSwitchable(element) {
                addWindow(element, app: app)
            } else {
                // Some apps set the subrole a moment after creating the window.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.addWindow(element, app: app)
                }
            }

        case kAXFocusedWindowChangedNotification:
            // The element is the newly focused window. Pick it up if we missed its creation.
            if trackedID(for: element, pid: pid) == nil, let app = NSRunningApplication(processIdentifier: pid) {
                addWindow(element, app: app)
            }
            // Only the frontmost app's focus counts as "used". A background
            // app shuffling its own windows (a dialog closing, a tab torn
            // off) shouldn't jump ahead of what you're actually using. When
            // that app is activated later, appActivated() picks it up.
            if let id = trackedID(for: element, pid: pid),
               pid == NSWorkspace.shared.frontmostApplication?.processIdentifier {
                touch(id)
                if let window = windows[id] { onWindowFocused?(window) }
            }

        case kAXUIElementDestroyedNotification:
            if let id = trackedID(for: element, pid: pid) {
                removeWindow(id)
                schedulePairCheck()
            }

        case kAXMovedNotification, kAXResizedNotification:
            if let id = trackedID(for: element, pid: pid), let frame = element.frame {
                windows[id]?.frame = frame
                schedulePairCheck()
                if let window = windows[id] { onWindowMoved?(window) }
            }

        case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            if let id = trackedID(for: element, pid: pid) {
                windows[id]?.isMinimized = notification == kAXWindowMiniaturizedNotification
                schedulePairCheck()
                if let window = windows[id] { onWindowMinimizedChanged?(window) }
            }

        case kAXTitleChangedNotification:
            if let id = trackedID(for: element, pid: pid) {
                windows[id]?.title = element.title ?? ""
                if let window = windows[id] { onWindowTitleChanged?(window) }
            }

        default:
            break
        }
    }

    // MARK: Pairs

    private func schedulePairCheck() {
        pairCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkPairs() }
        pairCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pairCheckDebounce, execute: work)
    }

    private func checkPairs() {
        // Only windows on the current Space can pair now: a window left on
        // another Space keeps its old frame and must not pair with one here.
        // CGWindowList gives on-screen window IDs without Screen Recording.
        let onScreen = Self.onScreenWindowIDs()
        let candidates = orderedWindows.filter { $0.isVisible && onScreen.contains($0.id) }.map {
            PairDetector.Window(id: $0.id, frame: $0.frame)
        }
        let screens = ScreenGeometry.visibleFramesInAXSpace()
        var newPairs = PairDetector.detectPairs(windows: candidates, screens: screens, previous: pairs)

        // Keep pairs that are both on another Space: switching away from a
        // tiled pair shouldn't unlink it.
        let paired = Set(newPairs.flatMap { [$0.left, $0.right] })
        newPairs += pairs.filter { pair in
            [pair.left, pair.right].allSatisfy { id in
                !onScreen.contains(id) && !paired.contains(id) && windows[id]?.isVisible == true
            }
        }

        let old = Set(pairs), new = Set(newPairs)
        for pair in new.subtracting(old) {
            Log.pairs.notice("pair detected: \(self.describe(pair.left), privacy: .public) + \(self.describe(pair.right), privacy: .public)")
        }
        for pair in old.subtracting(new) {
            Log.pairs.notice("pair unlinked: \(self.describe(pair.left), privacy: .public) + \(self.describe(pair.right), privacy: .public)")
        }
        pairs = newPairs
    }

    static func onScreenWindowIDs() -> Set<CGWindowID> {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        return Set(info.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    func describe(_ id: CGWindowID) -> String {
        windows[id]?.label ?? "window \(id)"
    }
}
