import AppKit

/// One top-level window Flock knows about.
struct TrackedWindow {
    /// CGWindowID: stable while the window exists, but new after an app restart.
    let id: CGWindowID
    let element: AXElement
    let pid: pid_t
    let appName: String
    let bundleID: String?

    var title: String
    /// Frame in AX global coordinates (top-left origin of the primary display).
    var frame: CGRect
    var isMinimized: Bool
    var isAppHidden: Bool

    /// Visible on screen right now (so it can take part in a tiled pair).
    var isVisible: Bool { !isMinimized && !isAppHidden }

    /// Short human label for logs and menus, e.g. `Safari "Apple"`.
    var label: String {
        title.isEmpty ? appName : "\(appName) \u{201C}\(title)\u{201D}"
    }
}
