import Foundation

/// A name and/or color you give a window, a Chrome profile, or a whole app.
struct Tag: Codable, Equatable {
    var name: String?
    /// 0xRRGGBB, or nil for no color.
    var colorRGB: UInt32?

    var isEmpty: Bool { (name?.isEmpty ?? true) && colorRGB == nil }
}

/// What a tag applies to. Keys are strings so the JSON file stays readable.
enum TagScope: Hashable {
    /// One window. CGWindowIDs survive a Flock restart but not an app
    /// restart, so these tags last as long as the window does.
    case window(bundleID: String, windowID: UInt32)
    /// Every window of one Chrome profile. Keyed by the profile's folder
    /// ("Default", "Profile 1"), which doesn't change when you rename it.
    case profile(bundleID: String, directory: String)
    /// Every window of an app.
    case app(bundleID: String)

    var key: String {
        switch self {
        case let .window(bundleID, windowID): return "window:\(bundleID):\(windowID)"
        case let .profile(bundleID, directory): return "profile:\(bundleID):\(directory)"
        case let .app(bundleID): return "app:\(bundleID)"
        }
    }
}

/// Saves tags to ~/Library/Application Support/Flock/tags.json.
///
/// The lookup logic is Foundation-only and unit-tested; pass a different
/// `fileURL` (or nil for memory only) in tests.
final class TagStore {
    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Flock/tags.json")

    private(set) var tags: [String: Tag] = [:]
    private let fileURL: URL?
    private let bootTime: Int

    /// On disk: the tags plus the boot they were saved in.
    private struct File: Codable {
        var bootTime: Int
        var tags: [String: Tag]
    }

    /// - Parameter bootTime: when the Mac last started (seconds since 1970).
    ///   Window IDs restart from scratch after a reboot, so window tags from
    ///   an earlier boot are dropped on load. Injectable for tests.
    init(fileURL: URL? = TagStore.defaultURL, bootTime: Int = TagStore.currentBootTime()) {
        self.fileURL = fileURL
        self.bootTime = bootTime
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }

        if let file = try? JSONDecoder().decode(File.self, from: data) {
            tags = file.tags
            if file.bootTime != bootTime { dropWindowTags() }
        } else if let plain = try? JSONDecoder().decode([String: Tag].self, from: data) {
            // Older format without a boot time: window tags can't be trusted.
            tags = plain
            dropWindowTags()
        }
    }

    /// Seconds since 1970 when the Mac booted, from sysctl kern.boottime.
    static func currentBootTime() -> Int {
        var mib = [CTL_KERN, KERN_BOOTTIME]
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctl(&mib, 2, &value, &size, nil, 0) == 0 else { return 0 }
        return Int(value.tv_sec)
    }

    private func dropWindowTags() {
        let stale = tags.keys.filter { $0.hasPrefix("window:") }
        guard !stale.isEmpty else { return }
        stale.forEach { tags.removeValue(forKey: $0) }
        save()
    }

    func tag(for scope: TagScope) -> Tag? { tags[scope.key] }

    /// Sets or (with an empty tag) clears a tag, then saves.
    func set(_ tag: Tag?, for scope: TagScope) {
        if let tag, !tag.isEmpty {
            tags[scope.key] = tag
        } else {
            tags.removeValue(forKey: scope.key)
        }
        save()
    }

    /// The tag that applies to a window, most specific first: the window's
    /// own tag, then its Chrome profile's, then its app's. Name and color are
    /// resolved separately, so a window can take its name from its own tag
    /// and its color from its profile.
    func resolve(bundleID: String?, windowID: UInt32, profileDirectory: String?) -> Tag {
        guard let bundleID else { return Tag() }
        var scopes: [TagScope] = [.window(bundleID: bundleID, windowID: windowID)]
        if let profileDirectory { scopes.append(.profile(bundleID: bundleID, directory: profileDirectory)) }
        scopes.append(.app(bundleID: bundleID))

        let found = scopes.compactMap(tag(for:))
        return Tag(name: found.lazy.compactMap { $0.name?.isEmpty == false ? $0.name : nil }.first,
                   colorRGB: found.lazy.compactMap(\.colorRGB).first)
    }

    /// Drops window tags for windows that no longer exist.
    func pruneWindowTags(keeping liveKeys: Set<String>) {
        let stale = tags.keys.filter { $0.hasPrefix("window:") && !liveKeys.contains($0) }
        guard !stale.isEmpty else { return }
        stale.forEach { tags.removeValue(forKey: $0) }
        save()
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(File(bootTime: bootTime, tags: tags)).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Flock: couldn't save tags: \(error.localizedDescription)")
        }
    }
}
