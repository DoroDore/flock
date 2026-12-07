import AppKit

/// Combines Chrome profile detection and saved tags into what the UI shows
/// for a window: its title, a subtitle, and a color.
@MainActor
final class WindowIdentity {
    /// Where a card's subtitle came from, which picks the chip's glyph.
    enum SubtitleKind { case tag, chromeProfile, app }

    /// Colors for Chrome profiles that have none of their own, when there's
    /// more than one profile to tell apart.
    private static let fallbackColors: [NSColor] = [
        .systemRed, .systemOrange, .systemYellow, .systemGreen,
        .systemTeal, .systemBlue, .systemPurple, .systemPink,
    ]

    struct Description {
        /// Title without Chrome's profile suffix.
        let title: String
        /// Tag name, else Chrome profile name, else app name.
        let subtitle: String
        let subtitleKind: SubtitleKind
        /// Tag color, else the Chrome profile's color (or a stable fallback
        /// when there are several profiles), else nil.
        let color: NSColor?
        /// Set for Chrome windows whose profile we recognized.
        let profile: ChromeProfileResolver.Profile?
        /// Profile name from the title even if Local State doesn't list it.
        let profileName: String?
    }

    let tags: TagStore
    /// One store per Chrome channel (stable, Beta, Dev, Canary), created on use.
    private var chromeStores: [String: ChromeProfileStore] = [:]

    /// Each app's icon colour, worked out once per app.
    private var iconTints: [String: NSColor] = [:]

    init(tags: TagStore) {
        self.tags = tags
    }

    func describe(_ window: TrackedWindow) -> Description {
        var title = window.title
        var profile: ChromeProfileResolver.Profile?
        var profileName: String?
        var profileCount = 0

        if let bundleID = window.bundleID, let channel = ChromeProfileResolver.channels[bundleID] {
            let store = chromeStores[bundleID] ?? ChromeProfileStore(channel: channel)
            chromeStores[bundleID] = store
            let resolver = store.resolver
            profileCount = resolver.profiles.count
            let parsed = resolver.parse(title: window.title)
            title = parsed.pageTitle
            profile = parsed.profileName.flatMap(resolver.profile(named:))
            // Show the profile's own name even if the title used the account name.
            profileName = profile?.name ?? parsed.profileName
            // Only one profile exists: Chrome adds no suffix, so it's that one.
            if profileName == nil, resolver.profiles.count == 1 {
                profile = resolver.profiles.first
                profileName = profile?.name
            }
        }

        let tag = tags.resolve(bundleID: window.bundleID, windowID: window.id,
                               profileDirectory: profile?.directory)
        var color = (tag.colorRGB ?? profile?.colorRGB).map(NSColor.init(rgb:))
        if color == nil, let profile, profileCount > 1 {
            let index = WindowTitle.fallbackColorIndex(for: profile.directory, count: Self.fallbackColors.count)
            color = Self.fallbackColors[index]
        }

        let subtitle: String
        let kind: SubtitleKind
        if let name = tag.name {
            (subtitle, kind) = (name, .tag)
        } else if let profileName {
            (subtitle, kind) = (profileName, .chromeProfile)
        } else {
            (subtitle, kind) = (window.appName, .app)
        }

        return Description(
            title: title,
            subtitle: subtitle,
            subtitleKind: kind,
            color: color,
            profile: profile,
            profileName: profileName
        )
    }
}

// MARK: - Icon colour

extension WindowIdentity {
    /// The colour a window's crane is tinted with when it has no tag or
    /// Chrome profile colour: the most prominent colour in its app's icon.
    func iconTint(for window: TrackedWindow, icon: NSImage) -> NSColor {
        let key = window.bundleID ?? "pid:\(window.pid)"
        if let cached = iconTints[key] { return cached }
        let color = Self.dominantColor(of: icon) ?? .systemGray
        iconTints[key] = color
        return color
    }

    /// Draws the icon into a 32x32 bitmap and picks its colour.
    static func dominantColor(of icon: NSImage) -> NSColor? {
        let side = 32
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            var rect = CGRect(x: 0, y: 0, width: side, height: side)
            guard let image = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: rect)
            return true
        }
        guard drawn, let rgb = IconTint.dominantColor(rgba: bytes, width: side, height: side) else { return nil }
        return NSColor(rgb: rgb)
    }
}

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255,
                  alpha: 1)
    }
}
