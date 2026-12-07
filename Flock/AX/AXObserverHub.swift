import AppKit
import ApplicationServices

/// Owns one `AXObserver` per running app and forwards its notifications to a
/// single handler on the main thread.
///
/// How AX observation works: an `AXObserver` is tied to one process. You add
/// notifications to specific elements (the app element, or a window element),
/// and add the observer's run loop source to a run loop. macOS then calls a
/// C callback on that run loop whenever the notification fires. No polling.
@MainActor
final class AXObserverHub {
    /// App-level notifications, registered on the application element.
    static let appNotifications = [
        kAXWindowCreatedNotification,
        kAXFocusedWindowChangedNotification,
    ]

    /// Per-window notifications, registered on each window element.
    static let windowNotifications = [
        kAXUIElementDestroyedNotification,
        kAXMovedNotification,
        kAXResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXTitleChangedNotification,
    ]

    /// Called for every notification: (process, notification name, element).
    var handler: ((pid_t, String, AXElement) -> Void)?

    private var observers: [pid_t: AXObserver] = [:]

    /// Starts observing an app. Returns false if the app isn't ready to be
    /// observed yet (common right after launch); the caller may retry.
    @discardableResult
    func observeApp(pid: pid_t) -> Bool {
        if observers[pid] != nil { return true }

        var observer: AXObserver?
        guard AXObserverCreate(pid, axCallback, &observer) == .success, let observer else {
            return false
        }

        let app = AXElement.application(pid: pid)
        let context = Unmanaged.passUnretained(self).toOpaque()
        var anyAdded = false
        for name in Self.appNotifications {
            let error = AXObserverAddNotification(observer, app.ref, name as CFString, context)
            if error == .success || error == .notificationAlreadyRegistered { anyAdded = true }
        }
        guard anyAdded else { return false }

        // Common modes so events keep arriving while a menu is open.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
        return true
    }

    /// Registers the per-window notifications on one window element.
    func observeWindow(_ window: AXElement, pid: pid_t) {
        guard let observer = observers[pid] else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.windowNotifications {
            AXObserverAddNotification(observer, window.ref, name as CFString, context)
        }
    }

    func stopObserving(pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    func stopAll() {
        for pid in Array(observers.keys) { stopObserving(pid: pid) }
    }

    fileprivate func dispatch(observer: AXObserver, element: AXUIElement, notification: String) {
        guard let pid = observers.first(where: { $0.value === observer })?.key else { return }
        handler?(pid, notification, AXElement(element))
    }
}

/// The C callback macOS invokes. It runs on the main run loop because that's
/// where we added the observer's source, so hopping onto the main actor is safe.
private func axCallback(observer: AXObserver,
                        element: AXUIElement,
                        notification: CFString,
                        refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let hub = Unmanaged<AXObserverHub>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated {
        hub.dispatch(observer: observer, element: element, notification: notification as String)
    }
}
