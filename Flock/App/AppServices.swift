import AppKit

/// Everything that needs Accessibility permission, created together once
/// it's granted and torn down together if it's revoked.
@MainActor
final class AppServices {
    let tracker = WindowTracker()
    let tags = TagStore()
    let identity: WindowIdentity
    let perch = PerchStore()
    let percher: Percher
    let switcher: SwitcherController
    let perchPanel: PerchPanelController
    lazy var settings = SettingsWindowController(hotkey: switcher.hotkey)
    let tagEditor = TagEditorWindowController()

    init() {
        identity = WindowIdentity(tags: tags)
        percher = Percher(store: perch, tracker: tracker)
        switcher = SwitcherController(tracker: tracker, identity: identity,
                                      shortcut: .loadSwitcher(), perchShortcut: .loadPerch())
        let switcher = switcher
        perchPanel = PerchPanelController(store: perch, percher: percher, tracker: tracker,
                                          makeMember: { switcher.member(for: $0) })
    }

    func start() {
        // Cap every Accessibility call Flock makes at 1 second (the default is
        // about 6), so one hung app can't freeze Flock. Set on the
        // system-wide element, this applies to every element in the process.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        pruneStaleWindowTags()
        // Windows an older Flock parked and never put back (it crashed).
        LegacyPerch.restoreLeftovers()
        tracker.onWindowRemoved = { [weak self] window in
            guard let self else { return }
            self.percher.windowRemoved(window)
            guard let bundleID = window.bundleID else { return }
            let scope = TagScope.window(bundleID: bundleID, windowID: window.id)
            if self.tags.tag(for: scope) != nil { self.tags.set(nil, for: scope) }
        }
        tracker.onWindowTitleChanged = { [weak self] in self?.percher.windowTitleChanged($0) }
        tracker.onWindowAdded = { [weak self] in self?.perchPanel.windowAdded($0) }
        switcher.onPerch = { [weak self] in self?.percher.toggleFrontmost() }

        tracker.start()
        percher.start()
        perchPanel.start()
        switcher.start()
    }

    /// The perch never moves windows, so there's nothing to put back: it
    /// stays saved for the next start.
    func stop() {
        // Close windows bound to these services (they'd point at a stopped
        // tap and tracker if permission comes back).
        settings.close()
        tagEditor.close()
        switcher.stop()
        perchPanel.stop()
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
