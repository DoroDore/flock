import Foundation

/// Works out which Chrome profile a window belongs to.
///
/// Finding (Phase 1): when more than one profile exists, Chrome on macOS ends
/// every window title with ` - Google Chrome - <profile name>`, e.g.
/// `Inbox - Google Chrome - Alexander`. The profile names come from Chrome's
/// `Local State` file, so we match the suffix against those known names. That
/// way a page title that itself contains " - " can't fool us.
///
/// Foundation only (no AppKit, no AX), so it's unit-tested.
struct ChromeProfileResolver {
    /// A profile from Local State.
    struct Profile: Equatable {
        /// Folder name, e.g. "Default" or "Profile 1". Stable across renames.
        let directory: String
        /// The profile's local name, e.g. "Alexander".
        let name: String
        /// Chrome's highlight color for the profile, as 0xRRGGBB.
        let colorRGB: UInt32?
        /// Every name Chrome might put in a window title for this profile.
        /// Usually the local name, but a signed-in profile can show its
        /// Google account name, or "Account (local)" when they differ.
        var titleNames: [String]

        init(directory: String, name: String, colorRGB: UInt32?, titleNames: [String]? = nil) {
            self.directory = directory
            self.name = name
            self.colorRGB = colorRGB
            self.titleNames = titleNames ?? [name]
        }
    }

    /// Result of splitting a Chrome window title.
    struct Parsed: Equatable {
        /// The page title without Chrome's suffix.
        let pageTitle: String
        /// The profile name from the suffix, if there was one.
        let profileName: String?
    }

    /// Each Chrome channel has its own profiles, Local State file and title.
    struct Channel {
        let bundleID: String
        /// Folder under ~/Library/Application Support.
        let folder: String
        /// What Chrome puts between the page title and the profile name.
        let marker: String

        var localStateURL: URL {
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support")
                .appendingPathComponent(folder)
                .appendingPathComponent("Local State")
        }
    }

    static let channels: [String: Channel] = Dictionary(uniqueKeysWithValues: [
        Channel(bundleID: "com.google.Chrome", folder: "Google/Chrome", marker: " - Google Chrome"),
        Channel(bundleID: "com.google.Chrome.beta", folder: "Google/Chrome Beta", marker: " - Google Chrome Beta"),
        Channel(bundleID: "com.google.Chrome.dev", folder: "Google/Chrome Dev", marker: " - Google Chrome Dev"),
        Channel(bundleID: "com.google.Chrome.canary", folder: "Google/Chrome Canary", marker: " - Google Chrome Canary"),
    ].map { ($0.bundleID, $0) })

    let profiles: [Profile]
    private let marker: String

    init(profiles: [Profile], marker: String = " - Google Chrome") {
        self.profiles = profiles
        self.marker = marker
    }

    /// Splits a title into page title and profile name.
    ///
    /// - `"Inbox - Google Chrome - Alexander"` → ("Inbox", "Alexander")
    /// - `"Inbox - Google Chrome"` → ("Inbox", nil) (only one profile exists)
    /// - anything else → (title, nil)
    func parse(title: String) -> Parsed {
        // Prefer an exact known-name match, longest name first so that
        // "Alex" can't steal a title that ends in "Alexander".
        let known = profiles.flatMap { $0.titleNames }.sorted { $0.count > $1.count }
        for name in known {
            let suffix = marker + " - " + name
            if title.hasSuffix(suffix) {
                return Parsed(pageTitle: String(title.dropLast(suffix.count)), profileName: name)
            }
        }
        if title.hasSuffix(marker) {
            return Parsed(pageTitle: String(title.dropLast(marker.count)), profileName: nil)
        }
        // Unknown name (Local State unreadable or a brand-new profile): take
        // whatever follows the last marker.
        if let range = title.range(of: marker + " - ", options: .backwards) {
            let name = String(title[range.upperBound...])
            if !name.isEmpty, !name.contains(" - ") {
                return Parsed(pageTitle: String(title[..<range.lowerBound]), profileName: name)
            }
        }
        return Parsed(pageTitle: title, profileName: nil)
    }

    /// The profile a title name belongs to.
    func profile(named name: String) -> Profile? {
        profiles.first { $0.titleNames.contains(name) }
    }
}

// MARK: - Local State

extension ChromeProfileResolver {
    /// Parses the `profile.info_cache` section of Chrome's Local State JSON.
    static func profiles(fromLocalState data: Data) -> [Profile] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = json["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: [String: Any]] else { return [] }

        return cache.compactMap { directory, info in
            guard let name = info["name"] as? String, !name.isEmpty else { return nil }
            // Colors are stored as signed 32-bit ARGB integers.
            let argb = (info["profile_highlight_color"] as? NSNumber)?.int64Value
                ?? (info["default_avatar_fill_color"] as? NSNumber)?.int64Value
            let rgb = argb.map { UInt32(truncatingIfNeeded: $0) & 0x00FF_FFFF }

            // The Google account's name, if the profile is signed in.
            let given = (info["gaia_given_name"] as? String) ?? ""
            let gaia = given.isEmpty ? ((info["gaia_name"] as? String) ?? "") : given
            var names = [name]
            if !gaia.isEmpty, gaia.caseInsensitiveCompare(name) != .orderedSame {
                names += ["\(gaia) (\(name))", gaia]
            }
            return Profile(directory: directory, name: name, colorRGB: rgb, titleNames: names)
        }
        .sorted { $0.directory < $1.directory }
    }
}

/// Loads Local State and reloads it only when the file changes on disk (a
/// cheap modification-date check), so callers can ask for it on every use.
final class ChromeProfileStore {
    let channel: ChromeProfileResolver.Channel
    private var cached: ChromeProfileResolver
    private var cachedDate: Date?

    init(channel: ChromeProfileResolver.Channel) {
        self.channel = channel
        cached = ChromeProfileResolver(profiles: [], marker: channel.marker)
    }

    var resolver: ChromeProfileResolver {
        let url = channel.localStateURL
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if date != cachedDate {
            cachedDate = date
            let data = (try? Data(contentsOf: url)) ?? Data()
            cached = ChromeProfileResolver(profiles: ChromeProfileResolver.profiles(fromLocalState: data),
                                           marker: channel.marker)
        }
        return cached
    }
}
