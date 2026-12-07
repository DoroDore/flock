import AppKit

/// Converts between the two coordinate systems macOS uses for screen space.
///
/// - **Cocoa / NSScreen**: origin at the *bottom-left* of the primary display,
///   y grows *upward*.
/// - **Accessibility / CoreGraphics**: origin at the *top-left* of the primary
///   display, y grows *downward*.
///
/// The "primary" display is the one that holds the menu bar in System Settings
/// → Displays. It is always `NSScreen.screens[0]` and its Cocoa frame always
/// starts at (0, 0). Other displays sit around it with positive or negative
/// offsets in both systems. Because both systems share the same x axis and the
/// same zero line (the primary display's top edge in AX is its bottom edge
/// height away in Cocoa), the conversion is one flip that works both ways:
///
///     y' = primaryHeight - (y + height)
enum ScreenGeometry {
    /// Flips a rect between Cocoa and AX space. Applying it twice is a no-op.
    static func flip(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX,
               y: primaryScreenHeight - rect.maxY,
               width: rect.width,
               height: rect.height)
    }

    /// Flips a point between Cocoa and AX space.
    static func flip(_ point: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }

    /// Height of the primary display, the pivot for every conversion.
    @MainActor
    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    /// Each display's visible frame (minus menu bar and Dock), in AX space.
    @MainActor
    static func visibleFramesInAXSpace() -> [CGRect] {
        let height = primaryScreenHeight
        return NSScreen.screens.map { flip($0.visibleFrame, primaryScreenHeight: height) }
    }

    /// Each display's full frame (including menu bar and Dock), in AX space.
    @MainActor
    static func displayFramesInAXSpace() -> [CGRect] {
        let height = primaryScreenHeight
        return NSScreen.screens.map { flip($0.frame, primaryScreenHeight: height) }
    }
}
