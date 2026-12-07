import AppKit

/// Owns the app's long-lived objects and starts the Accessibility-dependent
/// services once permission is granted.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let permission = AccessibilityPermission()
    private var services: AppServices?
    private var statusMenu: StatusMenu?
    private var onboarding: PermissionWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // For checking the UI in the other appearance without changing the
        // system setting: launch with `-debugAppearance dark` (or light).
        switch UserDefaults.standard.string(forKey: "debugAppearance") {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        #endif
        statusMenu = StatusMenu(
            permission: permission,
            servicesProvider: { [weak self] in self?.services },
            showOnboarding: { [weak self] in self?.showOnboarding() }
        )

        // Re-evaluate whenever macOS says the trust state changed.
        permission.onChange = { [weak self] trusted in
            self?.permissionChanged(trusted: trusted)
        }

        if permission.isTrusted {
            startServices()
        } else {
            showOnboarding()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Never leave windows stranded in a corner when Flock quits.
        // Asked live: the cached state can lag a revoke by a moment.
        services?.stop(restoringParked: AXIsProcessTrusted())
    }

    private func permissionChanged(trusted: Bool) {
        // (The status menu reads the permission state each time it opens.)
        if trusted {
            onboarding?.close()
            onboarding = nil
            startServices()
        } else {
            // Permission revoked while running: AX calls and the event tap
            // stop working, so shut them down cleanly.
            services?.stop(restoringParked: false)
            services = nil
            Log.app.notice("Accessibility permission revoked; tracking stopped")
        }
    }

    private func startServices() {
        guard services == nil else { return }
        let services = AppServices()
        services.start()
        self.services = services
        Log.app.notice("Accessibility granted; tracking started")
    }

    private func showOnboarding() {
        if onboarding == nil {
            onboarding = PermissionWindowController(permission: permission)
        }
        onboarding?.show()
    }
}
