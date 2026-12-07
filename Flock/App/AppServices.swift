import AppKit

/// Everything that needs Accessibility permission, created together once
/// it's granted and torn down together if it's revoked.
@MainActor
final class AppServices {
    let tracker = WindowTracker()
    let tags = TagStore()
    let identity: WindowIdentity
    let perch = PerchStore()
    let parker: Parker
    let switcher: SwitcherController
    let perchPanel: PerchPanelController
    lazy var settings = SettingsWindowController(hotkey: switcher.hotkey)
    let tagEditor = TagEditorWindowController()

    init() {
        identity = WindowIdentity(tags: tags)
        parker = Parker(store: perch, tracker: tracker)
        switcher = SwitcherController(tracker: tracker, identity: identity, parker: parker,
                                      shortcut: .loadSwitcher(), parkShortcut: .loadPark(),
                                      restoreShortcut: .loadRestore())
        let switcher = switcher
        perchPanel = PerchPanelController(store: perch, parker: parker, tracker: tracker,
                                          makeMember: { switcher.member(for: $0) })
    }

    func start() {
        // Cap every Accessibility call Flock makes at 1 second (the default is
        // about 6), so one hung app can't freeze Flock. Set on the
        // system-wide element, this applies to every element in the process.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        pruneStaleWindowTags()
        tracker.onWindowRemoved = { [weak self] window in
            guard let self else { return }
            self.parker.windowRemoved(window)
            guard let bundleID = window.bundleID else { return }
            let scope = TagScope.window(bundleID: bundleID, windowID: window.id)
            if self.tags.tag(for: scope) != nil { self.tags.set(nil, for: scope) }
        }
        tracker.onWindowAdded = { [weak self] in self?.parker.windowAdded($0) }
        tracker.onWindowMoved = { [weak self] in self?.parker.windowMoved($0) }
        tracker.onWindowMinimizedChanged = { [weak self] in self?.parker.windowMinimizedChanged($0) }
        tracker.onWindowTitleChanged = { [weak self] in self?.parker.windowTitleChanged($0) }
        tracker.onWindowFocused = { [weak self] in self?.parker.windowFocused($0) }
        switcher.onPark = { [weak self] in self?.parker.parkFrontmost() }
        switcher.onRestoreLast = { [weak self] in self?.perchPanel.restoreLast() }

        tracker.start()
        parker.start()
        perchPanel.start()
        switcher.start()
    }

    /// - Parameter restoringParked: put every parked window back first. True
    ///   on quit. False when Accessibility was revoked: then nothing can be
    ///   moved, so the perch stays saved and is restored on the next start.
    func stop(restoringParked: Bool) {
        // Close windows bound to these services (they'd point at a stopped
        // tap and tracker if permission comes back).
        settings.close()
        tagEditor.close()
        switcher.stop()
        if restoringParked { parker.restoreAll() }
        perchPanel.stop()
        parker.stop()
        tracker.stop()
    }

    /// Window IDs restart after a reboot, so an old window tag could land on
    /// an unrelated new window. Drop tags whose window no longer exists.
    /// CGWindowList covers every Space and needs no Screen Recording for IDs.
    private func pruneStaleWindowTags() {
        guard let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return }
        var live = Set<String>()
        for entry in info {
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { continue }
            live.insert(TagScope.window(bundleID: bundleID, windowID: id).key)
        }
        tags.pruneWindowTags(keeping: live)
    }

    /// Opens the tag editor for a window.
    func editTag(for window: TrackedWindow) {
        guard let bundleID = window.bundleID else { return }
        let description = identity.describe(window)
        let target = TagEditorView.Target(
            windowLabel: description.title.isEmpty ? window.appName : description.title,
            appName: window.appName,
            bundleID: bundleID,
            windowID: window.id,
            profile: description.profile
        )
        tagEditor.show(target: target, tags: tags)
    }
}
