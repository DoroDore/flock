import AppKit
import ApplicationServices

/// Brings a single window to the front, without the rest of its app's
/// windows. Public APIs can't: activating an app (`AXFrontmost`,
/// `NSRunningApplication.activate`) raises every window it has, so bringing
/// forward a popped-out Claude window drags the main one up behind it.
///
/// This is what AltTab does: SkyLight's `_SLPSSetFrontProcessWithOptions`
/// makes the app frontmost for just that window, and two synthetic events
/// make the window key. No SIP changes or extra permissions. The functions
/// are looked up at runtime, so if a macOS update removes them, `bringForward`
/// returns false and the caller falls back to activating the app.
@MainActor
enum SkyLight {
    private typealias SetFrontProcess = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> CGError
    private typealias PostEventRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

    /// `kCPSUserGenerated`: front for this one window, as if you clicked it.
    private static let userGenerated: UInt32 = 0x200

    private static let functions: (SetFrontProcess, PostEventRecord, ProcessForPID)? = {
        guard let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let setFront = dlsym(skyLight, "_SLPSSetFrontProcessWithOptions"),
              let post = dlsym(skyLight, "SLPSPostEventRecordTo"),
              // Deprecated, and unavailable to Swift, but still exported.
              let processForPID = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GetProcessForPID") else {
            Log.activation.error("SkyLight window ordering unavailable; activating whole apps")
            return nil
        }
        return (unsafeBitCast(setFront, to: SetFrontProcess.self),
                unsafeBitCast(post, to: PostEventRecord.self),
                unsafeBitCast(processForPID, to: ProcessForPID.self))
    }()

    /// Makes `windowID` the front window and its app the active one.
    /// Returns false if it couldn't, so the caller can fall back.
    static func bringForward(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let (setFront, post, processForPID) = functions else { return false }
        var psn = ProcessSerialNumber()
        guard processForPID(pid, &psn) == noErr,
              setFront(&psn, windowID, userGenerated) == .success else { return false }

        // A window-activation event record (layout as AltTab uses it), sent
        // as mouse-down then mouse-up, makes the window key.
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: windowID) { id in
            for i in 0..<MemoryLayout<CGWindowID>.size { bytes[0x3c + i] = id[i] }
        }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01
        _ = post(&psn, &bytes)
        bytes[0x08] = 0x02
        _ = post(&psn, &bytes)
        return true
    }
}
