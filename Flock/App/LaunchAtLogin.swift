import Foundation
import ServiceManagement

/// Opening Flock at login, as a login item (System Settings › General ›
/// Login Items). Off until you turn it on in Settings.
@MainActor
enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Only the copy in Applications can be a login item: a build from the
    /// project folder is replaced on every build.
    static var isInstalled: Bool {
        Bundle.main.bundleURL.deletingLastPathComponent().path == "/Applications"
    }

    /// Turns it on or off. Returns a message to show if that needs your
    /// attention, or nil if it simply worked.
    static func set(_ enabled: Bool) -> String? {
        let service = SMAppService.mainApp
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            Log.app.error("login item \(enabled ? "register" : "unregister", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return "Couldn't change the login item: \(error.localizedDescription)"
        }
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return "Allow Flock in System Settings › General › Login Items to finish turning it on."
        }
        return nil
    }
}
