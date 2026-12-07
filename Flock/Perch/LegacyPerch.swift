import AppKit
import ApplicationServices

/// Puts back windows that an older Flock *parked* (moved into a screen
/// corner, minimized, or hid their app) and never got to restore, because it
/// crashed or was killed. The perch no longer moves windows at all, so this
/// only ever runs once: it reads that version's `perch.json`, brings every
/// window it lists back, and deletes the file.
@MainActor
enum LegacyPerch {
    nonisolated static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Flock/perch.json")

    // The old file's shape: only the parts needed to put windows back.
    private struct File: Decodable {
        let bootTime: Int
        let items: [Item]
    }
    private struct Item: Decodable {
        let windows: [Window]
    }
    private struct Window: Decodable {
        let windowID: CGWindowID
        let pid: Int32
        let bundleID: String?
        let appName: String
        /// Where it was before parking, in AX space.
        let frame: CGRect
        /// "corner", "minimize" or "tucked".
        let method: String
    }

    static func restoreLeftovers(bootTime: Int = TagStore.currentBootTime()) {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        defer { try? FileManager.default.removeItem(at: fileURL) }
        // Window IDs restart after a reboot, so an older file's windows are gone.
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.bootTime == bootTime else { return }

        let visible = ScreenGeometry.visibleFramesInAXSpace()
        for window in file.items.flatMap(\.windows) {
            guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated,
                  app.bundleIdentifier == window.bundleID,
                  let element = AXElement.application(pid: window.pid).windows.first(where: { $0.windowID == window.windowID })
            else { continue }
            Log.perch.notice("putting back \(window.appName, privacy: .public) window parked by an older Flock")
            if window.method == "corner" {
                element.setFrame(RestoreFrame.frame(saved: window.frame, visibleFrames: visible))
            } else if element.isMinimized {
                element.set(kAXMinimizedAttribute, kCFBooleanFalse)
            }
            if app.isHidden { app.unhide() }
        }
    }
}
