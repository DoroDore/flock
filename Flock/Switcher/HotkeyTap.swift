import AppKit
@preconcurrency import CoreFoundation
import CoreGraphics
import os

/// A CGEventTap that watches the keyboard for the switcher and park shortcuts.
///
/// An event tap sees every key event in the login session before apps do,
/// and can drop events (that's how Option-Tab never reaches the frontmost
/// app). Creating an active keyboard tap needs Accessibility permission.
///
/// The tap runs on its own thread. While its callback runs, every key press
/// on the Mac waits, so it must never sit behind the main thread, where
/// Flock makes Accessibility calls into other apps that can stall. The
/// callback only runs the small state machine (under a lock) and hands
/// actions to the main queue.
final class HotkeyTap: @unchecked Sendable {
    /// Called on the main thread for each switcher (or park) action.
    @MainActor var onAction: ((SwitcherKeyLogic.Action) -> Void)?

    private struct State {
        var logic: SwitcherKeyLogic
        var isSuspended = false
        var tap: CFMachPort?
    }

    private let state: OSAllocatedUnfairLock<State>
    private var thread: Thread?
    private var runLoop: CFRunLoop?

    init(shortcut: Shortcut, parkShortcut: Shortcut? = nil, restoreShortcut: Shortcut? = nil) {
        state = OSAllocatedUnfairLock(initialState: State(
            logic: SwitcherKeyLogic(shortcut: shortcut, parkShortcut: parkShortcut,
                                    restoreShortcut: restoreShortcut)))
    }

    /// While true, every event passes through untouched (used while the
    /// shortcut recorder is listening).
    var isSuspended: Bool {
        get { state.withLock { $0.isSuspended } }
        set {
            state.withLock {
                $0.isSuspended = newValue
                if newValue { $0.logic.reset() }
            }
        }
    }

    var shortcut: Shortcut {
        get { state.withLock { $0.logic.shortcut } }
        set {
            state.withLock {
                $0.logic.shortcut = newValue
                $0.logic.reset()
            }
        }
    }

    var parkShortcut: Shortcut? {
        get { state.withLock { $0.logic.parkShortcut } }
        set { state.withLock { $0.logic.parkShortcut = newValue } }
    }

    var restoreShortcut: Shortcut? {
        get { state.withLock { $0.logic.restoreShortcut } }
        set { state.withLock { $0.logic.restoreShortcut = newValue } }
    }

    /// Ends a switch that was finished some other way (mouse click, panel
    /// closed), so the next key press starts fresh.
    func resetState() {
        state.withLock { $0.logic.reset() }
    }

    /// Returns false if macOS refused the tap (no Accessibility permission).
    @MainActor @discardableResult
    func start() -> Bool {
        guard thread == nil else { return true }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,             // active: we may drop events
            eventsOfInterest: mask,
            callback: hotkeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            Log.app.error("Couldn't create the keyboard event tap")
            return false
        }
        state.withLock { $0.tap = tap }

        // The thread keeps `self` alive until stop() ends its run loop, so
        // the unretained pointer handed to the callback stays valid.
        let ready = DispatchSemaphore(value: 0)
        // CFMachPort isn't marked Sendable, but handing it to the thread that
        // will own its run loop source is the documented way to use it.
        nonisolated(unsafe) let port = tap
        let thread = Thread { [self] in
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            self.runLoop = CFRunLoopGetCurrent()
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        thread.name = "Flock keyboard tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        self.thread = thread
        return true
    }

    @MainActor
    func stop() {
        let tap = state.withLock { s -> CFMachPort? in
            s.logic.reset()
            defer { s.tap = nil }
            return s.tap
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
        runLoop = nil
        thread = nil
    }

    /// Runs inside the tap callback, on the tap thread. Returns true to drop
    /// the event.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS turned the tap off; turn it straight back on. Any key
            // or modifier change in between was missed, so a switch in
            // progress can't be trusted: close it.
            let wasActive = state.withLock { s -> Bool in
                if let tap = s.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                let active = s.logic.isActive
                s.logic.reset()
                return active
            }
            Log.app.notice("Keyboard tap was disabled (\(type.rawValue)); re-enabled")
            if wasActive { send(.cancel) }
            return false
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.rawValue & Shortcut.relevantModifiers
        let input: SwitcherKeyLogic.Input
        switch type {
        case .keyDown:
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            input = .keyDown(keyCode: keyCode, flags: flags, isRepeat: isRepeat)
        case .keyUp:
            input = .keyUp(keyCode: keyCode, flags: flags)
        case .flagsChanged:
            input = .flagsChanged(flags: flags)
        default:
            return false
        }

        let output = state.withLock { s -> SwitcherKeyLogic.Output in
            s.isSuspended ? .pass : s.logic.handle(input)
        }
        if let action = output.action { send(action) }
        return output.swallow
    }

    private func send(_ action: SwitcherKeyLogic.Action) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onAction?(action) }
        }
    }
}

/// The C callback. Runs on the tap's own thread.
private func hotkeyTapCallback(proxy: CGEventTapProxy,
                               type: CGEventType,
                               event: CGEvent,
                               userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<HotkeyTap>.fromOpaque(userInfo).takeUnretainedValue()
    return tap.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
}
