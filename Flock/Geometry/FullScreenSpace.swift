import AppKit

/// Whether a display is showing a full-screen app (or a split-screen pair)
/// right now, as opposed to an ordinary desktop.
///
/// Public API can't tell: an always-on-top panel shows over full-screen apps
/// whether or not it asks to (`.fullScreenAuxiliary`). So this asks SkyLight
/// for the type of the Space the display is on, read-only, as yabai and
/// AltTab do (no SIP changes). Looked up at runtime: if a macOS update
/// removes the calls, it says no, and the perch just stays visible.
@MainActor
enum FullScreenSpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CurrentSpace = @convention(c) (Int32, CFString) -> UInt64
    private typealias SpaceType = @convention(c) (Int32, UInt64) -> Int32

    /// `SLSSpaceGetType` for a full-screen Space (0 is a desktop).
    private static let fullScreenType: Int32 = 4

    private static let functions: (Int32, CurrentSpace, SpaceType)? = {
        guard let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connection = dlsym(skyLight, "SLSMainConnectionID"),
              let current = dlsym(skyLight, "SLSManagedDisplayGetCurrentSpace"),
              let type = dlsym(skyLight, "SLSSpaceGetType") else {
            Log.perch.error("can't read Space types; the perch stays over full-screen apps")
            return nil
        }
        return (unsafeBitCast(connection, to: MainConnection.self)(),
                unsafeBitCast(current, to: CurrentSpace.self),
                unsafeBitCast(type, to: SpaceType.self))
    }()

    static func isShowing(on screen: NSScreen) -> Bool {
        guard let (connection, current, type) = functions,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue(),
              let uuidString = CFUUIDCreateString(nil, uuid) else { return false }
        let space = current(connection, uuidString)
        return space != 0 && type(connection, space) == fullScreenType
    }
}
