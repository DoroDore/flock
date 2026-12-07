import AppKit

/// Entry point. Flock is a plain AppKit app with no main window: it lives in the
/// menu bar (LSUIElement in Info.plist) and drives everything from AppDelegate.
@main
enum FlockApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Belt and braces with LSUIElement: never show a Dock icon.
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
