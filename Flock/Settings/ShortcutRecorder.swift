import AppKit
import SwiftUI

/// A small "click, then press a shortcut" field. No third-party packages.
///
/// While recording, Flock's own event tap has to stand aside (it would
/// otherwise swallow Option-Tab before this field sees it), so the field
/// reports when recording starts and stops.
struct ShortcutRecorder: NSViewRepresentable {
    @Binding var shortcut: Shortcut
    var onRecordingChange: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> RecorderField {
        let field = RecorderField()
        field.onRecord = { shortcut = $0 }
        field.onRecordingChange = onRecordingChange
        field.shortcut = shortcut
        return field
    }

    func updateNSView(_ field: RecorderField, context: Context) {
        field.shortcut = shortcut
        field.onRecord = { shortcut = $0 }
        field.onRecordingChange = onRecordingChange
    }
}

final class RecorderField: NSView {
    var shortcut: Shortcut? {
        didSet {
            // Changed from outside (e.g. the Reset button) while listening:
            // stop listening, so the switcher's tap isn't left suspended.
            if shortcut != oldValue { isRecording = false }
            needsDisplay = true
        }
    }
    var onRecord: ((Shortcut) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    /// Set after a shortcut without Control, Option or Command.
    private var showsHint = false { didSet { needsDisplay = true } }

    private var isRecording = false {
        didSet {
            showsHint = false
            needsDisplay = true
            if isRecording != oldValue { onRecordingChange?(isRecording) }
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 160, height: 24) }
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        isRecording = true
    }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { isRecording = false }
        super.viewWillMove(toWindow: newWindow)
    }

    /// Closing the window or clicking into another app doesn't take first
    /// responder away from this field, so watch for both and stop listening.
    /// Otherwise the switcher would stay suspended system-wide.
    private var stopObservers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObservers.forEach(NotificationCenter.default.removeObserver)
        stopObservers.removeAll()
        guard let window else { return }
        let names: [(Notification.Name, AnyObject?)] = [
            (NSWindow.didResignKeyNotification, window),
            (NSWindow.willCloseNotification, window),
            (NSApplication.didResignActiveNotification, nil),
        ]
        for (name, object) in names {
            stopObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: object, queue: .main
            ) { [weak self] _ in
                self?.stopRecording()
            })
        }
    }

    deinit {
        stopObservers.forEach(NotificationCenter.default.removeObserver)
    }

    private func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    // Cmd- combinations arrive here instead of keyDown.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording else { return super.performKeyEquivalent(with: event) }
        record(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            // Not listening. Handle the keys a field normally takes and drop
            // the rest; passing them to super makes AppKit beep (no sound).
            switch event.keyCode {
            case Shortcut.tabKeyCode:
                if event.modifierFlags.contains(.shift) {
                    window?.selectPreviousKeyView(self)
                } else {
                    window?.selectNextKeyView(self)
                }
            case 49, Shortcut.returnKeyCode:   // Space or Return starts listening
                isRecording = true
            default:
                break
            }
            return
        }
        record(event)
    }

    private func record(_ event: NSEvent) {
        let modifiers = UInt64(event.modifierFlags.rawValue) & Shortcut.relevantModifiers
        // Plain Esc cancels recording.
        if event.keyCode == Shortcut.escapeKeyCode, modifiers == 0 {
            isRecording = false
            return
        }
        let candidate = Shortcut(keyCode: event.keyCode, modifiers: modifiers,
                                 keyLabel: Self.label(for: event))
        guard candidate.isValidForSwitcher else {
            // Needs Control, Option or Command. Say so in the field (no beep:
            // Flock makes no sound).
            showsHint = true
            return
        }
        onRecord?(candidate)
        isRecording = false
    }

    static func label(for event: NSEvent) -> String {
        let named: [UInt16: String] = [
            48: "Tab", 49: "Space", 36: "Return", 51: "Delete", 53: "Esc",
            123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        if let name = named[event.keyCode] { return name }
        return (event.charactersIgnoringModifiers ?? "?").uppercased()
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.controlBackgroundColor).setFill()
        path.fill()
        (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.stroke()

        let text = showsHint ? "Add ⌃, ⌥ or ⌘"
            : isRecording ? "Type shortcut…"
            : (shortcut?.displayString ?? "Click to record")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: isRecording ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                  withAttributes: attributes)
    }
}
