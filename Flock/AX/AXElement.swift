import AppKit
import ApplicationServices

/// Private API that maps an AX window element to its CGWindowID. It isn't in
/// any public header, but it has been stable for years; AltTab, yabai and
/// Rectangle all rely on it. The window ID is the only stable handle for a
/// window while it exists (titles and frames change; AX elements can't be
/// compared across apps cheaply).
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

/// A thin, value-type wrapper over `AXUIElement` that turns the C-style
/// "copy attribute into an out-parameter" API into typed Swift properties.
///
/// Every getter returns nil on failure. AX calls fail routinely (the app is
/// busy, the window just closed, the attribute isn't supported), so callers
/// should treat nil as "unknown", never as an error worth surfacing.
struct AXElement: Hashable {
    let ref: AXUIElement

    init(_ ref: AXUIElement) { self.ref = ref }

    /// The application element for a process. Sets a short messaging timeout
    /// so a hung app can block us for at most a second instead of the
    /// default ~6 seconds.
    static func application(pid: pid_t) -> AXElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 1.0)
        return AXElement(element)
    }

    // MARK: Hashable (AXUIElement is a CFType; compare with CFEqual)

    static func == (lhs: AXElement, rhs: AXElement) -> Bool { CFEqual(lhs.ref, rhs.ref) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(ref)) }

    // MARK: Raw attribute access

    func rawValue(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(ref, attribute as CFString, &value)
        return error == .success ? value : nil
    }

    func attribute<T>(_ attribute: String) -> T? {
        rawValue(attribute) as? T
    }

    /// Names of every attribute this element supports. Used by the AX dump.
    var attributeNames: [String] {
        var names: CFArray?
        guard AXUIElementCopyAttributeNames(ref, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    @discardableResult
    func set(_ attribute: String, _ value: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(ref, attribute as CFString, value)
    }

    @discardableResult
    func perform(_ action: String) -> AXError {
        AXUIElementPerformAction(ref, action as CFString)
    }

    /// false once the UI element is gone (window closed, app quit). A busy
    /// app that times out still counts as alive.
    var isAlive: Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(ref, kAXRoleAttribute as CFString, &value) != .invalidUIElement
    }

    // MARK: Common attributes

    var role: String? { attribute(kAXRoleAttribute) }
    var subrole: String? { attribute(kAXSubroleAttribute) }
    var title: String? { attribute(kAXTitleAttribute) }
    var axDescription: String? { attribute(kAXDescriptionAttribute) }
    var help: String? { attribute(kAXHelpAttribute) }
    var identifier: String? { attribute(kAXIdentifierAttribute) }

    var children: [AXElement] {
        let refs: [AXUIElement]? = attribute(kAXChildrenAttribute)
        return refs?.map(AXElement.init) ?? []
    }

    /// An app element's windows (only those on the current Space, for most apps).
    var windows: [AXElement] {
        let refs: [AXUIElement]? = attribute(kAXWindowsAttribute)
        return refs?.map(AXElement.init) ?? []
    }

    var focusedWindow: AXElement? {
        guard let value = rawValue(kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXElement(value as! AXUIElement)
    }

    var isMinimized: Bool { attribute(kAXMinimizedAttribute) ?? false }

    /// Position of the top-left corner, in AX global coordinates
    /// (origin at the top-left of the primary display, y grows downward).
    var position: CGPoint? {
        guard let value = rawValue(kAXPositionAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    var size: CGSize? {
        guard let value = rawValue(kAXSizeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    /// The window frame in AX global coordinates (top-left origin).
    var frame: CGRect? {
        guard let position, let size else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// Full-screen windows live in their own Space and can't be moved.
    var isFullScreen: Bool { attribute("AXFullScreen") ?? false }

    @discardableResult
    func setPosition(_ point: CGPoint) -> AXError {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return .failure }
        return set(kAXPositionAttribute, value)
    }

    @discardableResult
    func setSize(_ size: CGSize) -> AXError {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return .failure }
        return set(kAXSizeAttribute, value)
    }

    /// Moves and resizes a window. Size, position, then size again: some
    /// apps clamp a size that doesn't fit at the old position, and others
    /// clamp a position that doesn't fit at the old size.
    @discardableResult
    func setFrame(_ frame: CGRect) -> AXError {
        setSize(frame.size)
        let moved = setPosition(frame.origin)
        if size != frame.size { setSize(frame.size) }
        return moved
    }

    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(ref, &id) == .success && id != 0 ? id : nil
    }

    var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(ref, &pid) == .success ? pid : nil
    }
}
