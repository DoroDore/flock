import AppKit

/// Combines Chrome profile detection and saved tags into what the UI shows
/// for a window: its title, a subtitle, and a color.
@MainActor
final class WindowIdentity {
    struct Description {
        /// Title without Chrome's profile suffix.
        let title: String
        /// Tag name, else Chrome profile name, else app name.
        let subtitle: String
        /// Tag color, else the Chrome profile's color, else nil.
        let color: NSColor?
        /// Set for Chrome windows whose profile we recognized.
        let profile: ChromeProfileResolver.Profile?
        /// Profile name from the title even if Local State doesn't list it.
        let profileName: String?
    }

    let tags: TagStore
    /// One store per Chrome channel (stable, Beta, Dev, Canary), created on use.
    private var chromeStores: [String: ChromeProfileStore] = [:]

    init(tags: TagStore) {
        self.tags = tags
    }

    func describe(_ window: TrackedWindow) -> Description {
        var title = window.title
        var profile: ChromeProfileResolver.Profile?
        var profileName: String?

        if let bundleID = window.bundleID, let channel = ChromeProfileResolver.channels[bundleID] {
            let store = chromeStores[bundleID] ?? ChromeProfileStore(channel: channel)
            chromeStores[bundleID] = store
            let resolver = store.resolver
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
        let colorRGB = tag.colorRGB ?? profile?.colorRGB

        return Description(
            title: title,
            subtitle: tag.name ?? profileName ?? window.appName,
            color: colorRGB.map(NSColor.init(rgb:)),
            profile: profile,
            profileName: profileName
        )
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
