import AppKit

/// The Debug submenu: window list, current pairs, and AX exploration tools.
/// Rebuilt every time it opens.
@MainActor
final class DebugMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Debug")
    private let trackerProvider: () -> WindowTracker?

    /// Dumps go here, e.g. ~/Library/Logs/Flock/ax-Google Chrome-2026-12-06 18.02.11.txt
    private let dumpFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Flock", isDirectory: true)

    init(trackerProvider: @escaping () -> WindowTracker?) {
        self.trackerProvider = trackerProvider
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let tracker = trackerProvider() else {
            menu.addItem(disabled("Not tracking (no Accessibility access)"))
            return
        }

        // Windows, most recently used first.
        let windows = tracker.orderedWindows
        let windowsItem = NSMenuItem(title: "Windows (\(windows.count))", action: nil, keyEquivalent: "")
        let windowsMenu = NSMenu()
        for window in windows {
            var title = window.label
            if window.isMinimized { title += "  (minimized)" }
            if window.isAppHidden { title += "  (hidden)" }
            let item = disabled(title)
            item.toolTip = "id \(window.id), pid \(window.pid), frame \(Self.format(window.frame))"
            if let bundleID = window.bundleID {
                let icon = NSWorkspace.shared.icon(forFile:
                    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path ?? "")
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
            }
            windowsMenu.addItem(item)
        }
        windowsItem.submenu = windowsMenu
        menu.addItem(windowsItem)
        menu.addItem(action("Copy Window List", #selector(copyWindowList)))

        // Pairs.
        menu.addItem(.separator())
        if tracker.pairs.isEmpty {
            menu.addItem(disabled("No tiled pairs"))
        } else {
            menu.addItem(disabled("Tiled pairs:"))
            for pair in tracker.pairs {
                let item = disabled("\(tracker.describe(pair.left))  +  \(tracker.describe(pair.right))")
                item.indentationLevel = 1
                menu.addItem(item)
            }
        }

        // AX exploration.
        menu.addItem(.separator())
        menu.addItem(action("Dump AX Tree of Frontmost Window", #selector(dumpFrontmost)))
        menu.addItem(action("Dump AX Tree with Chrome Accessibility On", #selector(dumpFrontmostEnhanced)))
        menu.addItem(action("Show Chrome Profiles (Local State)", #selector(showChromeProfiles)))
        menu.addItem(action("Open Dumps Folder", #selector(openDumpFolder)))
    }

    // MARK: Actions

    @objc private func copyWindowList() {
        guard let tracker = trackerProvider() else { return }
        var lines = tracker.orderedWindows.map { w in
            "\(w.id)\t\(w.appName)\t\(w.bundleID ?? "-")\tpid \(w.pid)\t\(Self.format(w.frame))"
                + (w.isMinimized ? "\tminimized" : "") + (w.isAppHidden ? "\thidden" : "")
                + "\t\(w.title)"
        }
        lines.append("")
        lines.append("Pairs: " + (tracker.pairs.isEmpty ? "none" :
            tracker.pairs.map { "\($0.left)+\($0.right)" }.joined(separator: ", ")))
        lines.append("Screens (AX space, visible): " +
            ScreenGeometry.visibleFramesInAXSpace().map(Self.format).joined(separator: ", "))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    @objc private func dumpFrontmost() {
        dump(enableChromeAccessibility: false)
    }

    @objc private func dumpFrontmostEnhanced() {
        dump(enableChromeAccessibility: true)
    }

    /// Dumps the focused window of the frontmost app. Opening a status-bar
    /// menu doesn't activate Flock, so "frontmost" is the app you were using.
    ///
    /// With `enableChromeAccessibility`, first sets `AXManualAccessibility`
    /// on the app. Chromium-based apps only build their full AX tree when an
    /// assistive app asks for it this way; it costs the app some CPU and
    /// memory, so we turn it back off after the dump.
    private func dump(enableChromeAccessibility: Bool) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let axApp = AXElement.application(pid: app.processIdentifier)
        let appName = app.localizedName ?? "app"

        let run: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            var text = "App: \(appName) (\(app.bundleIdentifier ?? "-"), pid \(app.processIdentifier))\n"
            text += "AXManualAccessibility: \(enableChromeAccessibility ? "set to true for this dump" : "untouched")\n"
            if let window = axApp.focusedWindow {
                text += "Window: \(window.title ?? "") (id \(window.windowID.map(String.init) ?? "?"))\n\n"
                text += AXTreeDump.dump(window)
            } else {
                text += "\nNo focused window found."
            }
            if enableChromeAccessibility {
                axApp.set("AXManualAccessibility", kCFBooleanFalse)
            }
            self.writeAndOpen(text, name: "ax-\(appName)")
        }

        if enableChromeAccessibility {
            let error = axApp.set("AXManualAccessibility", kCFBooleanTrue)
            Log.ax.notice("AXManualAccessibility on \(appName, privacy: .public): \(error.rawValue)")
            // Chrome builds its tree asynchronously after the flag flips.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: run)
        } else {
            run()
        }
    }

    @objc private func showChromeProfiles() {
        writeAndOpen(ChromeLocalState.describeProfiles(), name: "chrome-profiles")
    }

    @objc private func openDumpFolder() {
        try? FileManager.default.createDirectory(at: dumpFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dumpFolder)
    }

    // MARK: Helpers

    private func writeAndOpen(_ text: String, name: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let file = dumpFolder.appendingPathComponent("\(name)-\(formatter.string(from: Date())).txt")
        do {
            try FileManager.default.createDirectory(at: dumpFolder, withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(file)
            Log.app.notice("Wrote \(file.path, privacy: .public)")
        } catch {
            Log.app.error("Couldn't write dump: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private static func format(_ rect: CGRect) -> String {
        "(\(Int(rect.minX)), \(Int(rect.minY)) \(Int(rect.width))×\(Int(rect.height)))"
    }
}
