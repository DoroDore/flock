/// Text rules for how a window's title and subtitle appear on a card. Pure,
/// unit-tested.
enum WindowTitle {
    /// Removes a trailing " - App", " — App" or " – App" that repeats the app
    /// name, since the icon already says which app it is. A title that is
    /// only the app name is left alone.
    static func strippingAppSuffix(_ title: String, appName: String) -> String {
        guard !appName.isEmpty else { return title }
        for dash in [" - ", " — ", " – "] {
            let suffix = dash + appName
            if title.count > suffix.count, title.hasSuffix(suffix) {
                return String(title.dropLast(suffix.count))
            }
        }
        return title
    }

    /// A long title with no spaces (a file name, a URL) can't wrap, so it
    /// goes on one line with the middle cut out instead of the end.
    static func isSpaceless(_ title: String) -> Bool {
        title.count > 16 && !title.contains(where: \.isWhitespace)
    }

    /// The subtitle adds nothing when it just repeats the title, as with a
    /// window called "Messages" in Messages.
    static func subtitleRepeatsTitle(_ subtitle: String, title: String) -> Bool {
        subtitle.caseInsensitiveCompare(title) == .orderedSame
    }

    /// A stable index into a palette of `count` colors for a Chrome profile
    /// that has no color of its own. FNV-1a over the directory name, so it's
    /// the same on every launch (Swift's `hashValue` is not).
    static func fallbackColorIndex(for directory: String, count: Int) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in directory.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return Int(hash % UInt32(max(1, count)))
    }
}
