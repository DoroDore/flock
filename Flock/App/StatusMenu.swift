import AppKit

/// The menu bar item and its menu. The menu is rebuilt each time it opens, so
/// it always reflects the current permission state and window list.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    /// How many recent windows the Tag Window submenu lists.
    private static let tagMenuLimit = 25

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let permission: AccessibilityPermission
    private let servicesProvider: () -> AppServices?
    private let showOnboarding: () -> Void
    private lazy var debugMenu = DebugMenu(trackerProvider: { [weak self] in self?.servicesProvider()?.tracker })

    init(permission: AccessibilityPermission,
         servicesProvider: @escaping () -> AppServices?,
         showOnboarding: @escaping () -> Void) {
        self.permission = permission
        self.servicesProvider = servicesProvider
        self.showOnboarding = showOnboarding
        super.init()

        if let button = statusItem.button {
            button.image = CraneMenuBarIcon.image()
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let services = servicesProvider()

        if let services, permission.isTrusted {
            let hint = NSMenuItem(title: "Switch windows: \(services.switcher.hotkey.shortcut.displayString)",
                                  action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
            menu.addItem(.separator())
            let park = item("Park Window  \(services.switcher.hotkey.parkShortcut?.displayString ?? "")",
                            #selector(parkWindow))
            menu.addItem(park)
            let count = services.perch.items.count
            let last = item("Bring Back Last Parked  \(services.switcher.hotkey.restoreShortcut?.displayString ?? "")",
                            #selector(restoreLast))
            last.isEnabled = count > 0
            menu.addItem(last)
            let restoreAll = item(count > 0 ? "Bring Back All Parked (\(count))" : "Bring Back All Parked",
                                  #selector(restoreAll))
            restoreAll.isEnabled = count > 0
            menu.addItem(restoreAll)
            menu.addItem(.separator())
            menu.addItem(tagMenu(services))
        } else {
            menu.addItem(item("Grant Accessibility Permission…", #selector(openOnboarding)))
        }

        menu.addItem(.separator())
        let settingsItem = item("Settings…", #selector(openSettings), key: ",")
        settingsItem.isEnabled = services != nil
        menu.addItem(settingsItem)

        let debugItem = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        debugItem.submenu = debugMenu.menu
        debugItem.isEnabled = services != nil
        menu.addItem(debugItem)

        menu.addItem(.separator())
        menu.addItem(item("Quit Flock", #selector(quit), key: "q"))
    }

    /// "Tag Window ▸" listing recent windows; picking one opens the editor.
    private func tagMenu(_ services: AppServices) -> NSMenuItem {
        let parent = NSMenuItem(title: "Tag Window", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let windows = services.tracker.orderedWindows
        for window in windows.prefix(Self.tagMenuLimit) {
            let description = services.identity.describe(window)
            var title = description.title.isEmpty ? window.appName : description.title
            if title.count > 60 { title = String(title.prefix(60)) + "…" }
            let entry = NSMenuItem(title: title, action: #selector(tagWindow(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = NSNumber(value: window.id)
            entry.image = Self.icon(for: window, color: description.color)
            if description.subtitle != window.appName || description.color != nil {
                entry.toolTip = description.subtitle
            }
            submenu.addItem(entry)
        }
        if windows.count > Self.tagMenuLimit {
            let more = NSMenuItem(title: "\(windows.count - Self.tagMenuLimit) older windows not shown",
                                  action: nil, keyEquivalent: "")
            more.isEnabled = false
            submenu.addItem(more)
        }
        if windows.isEmpty {
            let none = NSMenuItem(title: "No windows", action: nil, keyEquivalent: "")
            none.isEnabled = false
            submenu.addItem(none)
        }
        parent.submenu = submenu
        return parent
    }

    /// The app icon, with a small dot in the tag color if there is one.
    private static func icon(for window: TrackedWindow, color: NSColor?) -> NSImage? {
        guard let appIcon = NSRunningApplication(processIdentifier: window.pid)?.icon else { return nil }
        let size = NSSize(width: 16, height: 16)
        return NSImage(size: size, flipped: false) { rect in
            appIcon.draw(in: rect)
            if let color {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: 10, y: 0, width: 6, height: 6)).fill()
            }
            return true
        }
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func tagWindow(_ sender: NSMenuItem) {
        guard let services = servicesProvider(),
              let id = (sender.representedObject as? NSNumber)?.uint32Value,
              let window = services.tracker.windows[id] else { return }
        services.editTag(for: window)
    }

    /// The menu doesn't activate Flock, so the frontmost window is still
    /// the one you were in.
    @objc private func parkWindow() { servicesProvider()?.parker.parkFrontmost() }
    @objc private func restoreLast() { servicesProvider()?.perchPanel.restoreLast() }
    @objc private func restoreAll() { servicesProvider()?.parker.restoreAll(activate: true) }
    @objc private func openSettings() { servicesProvider()?.settings.show() }
    @objc private func openOnboarding() { showOnboarding() }
    @objc private func quit() { NSApp.terminate(nil) }
}
