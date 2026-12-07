import XCTest

final class ChromeProfileResolverTests: XCTestCase {
    let resolver = ChromeProfileResolver(profiles: [
        .init(directory: "Default", name: "Alexander", colorRGB: 0xE9D4FF),
        .init(directory: "Profile 1", name: "school.example.edu", colorRGB: nil),
        .init(directory: "Profile 9", name: "Alex", colorRGB: nil),
    ])

    func testKnownProfileSuffix() {
        XCTAssertEqual(resolver.parse(title: "Inbox - Google Chrome - Alexander"),
                       .init(pageTitle: "Inbox", profileName: "Alexander"))
    }

    func testLongestNameWins() {
        // "Alex" is also a profile; "Alexander" must not be read as "Alex" + junk.
        XCTAssertEqual(resolver.parse(title: "X - Google Chrome - Alexander").profileName, "Alexander")
        XCTAssertEqual(resolver.parse(title: "X - Google Chrome - Alex").profileName, "Alex")
    }

    func testPageTitleWithDashesIsKept() {
        XCTAssertEqual(resolver.parse(title: "Quarterly Report - Google Docs - Google Chrome - Alexander"),
                       .init(pageTitle: "Quarterly Report - Google Docs", profileName: "Alexander"))
    }

    func testProfileNameWithDots() {
        XCTAssertEqual(resolver.parse(title: "Classroom - Google Chrome - school.example.edu").profileName,
                       "school.example.edu")
    }

    func testNoProfileSuffix() {
        XCTAssertEqual(resolver.parse(title: "Inbox - Google Chrome"),
                       .init(pageTitle: "Inbox", profileName: nil))
    }

    func testUnknownProfileFallsBackToLastSegment() {
        XCTAssertEqual(resolver.parse(title: "Inbox - Google Chrome - Work"),
                       .init(pageTitle: "Inbox", profileName: "Work"))
    }

    func testNonChromeTitleUntouched() {
        XCTAssertEqual(resolver.parse(title: "Notes - Draft"), .init(pageTitle: "Notes - Draft", profileName: nil))
    }

    func testAccountNameInTitleResolvesToProfile() throws {
        let json = """
        {"profile": {"info_cache": {
            "Profile 1": {"name": "school.example.edu", "gaia_given_name": "Alexander James", "gaia_name": "Alexander James Doe"}
        }}}
        """
        let r = ChromeProfileResolver(profiles: ChromeProfileResolver.profiles(fromLocalState: Data(json.utf8)))
        for title in ["Mail - Google Chrome - school.example.edu",
                      "Mail - Google Chrome - Alexander James (school.example.edu)",
                      "Mail - Google Chrome - Alexander James"] {
            let parsed = r.parse(title: title)
            XCTAssertEqual(parsed.pageTitle, "Mail", title)
            XCTAssertEqual(parsed.profileName.flatMap(r.profile(named:))?.directory, "Profile 1", title)
        }
    }

    func testBetaChannelUsesItsOwnMarker() {
        let beta = ChromeProfileResolver.channels["com.google.Chrome.beta"]!
        XCTAssertTrue(beta.localStateURL.path.hasSuffix("Google/Chrome Beta/Local State"))
        let r = ChromeProfileResolver(profiles: [.init(directory: "Default", name: "Work", colorRGB: nil)],
                                      marker: beta.marker)
        XCTAssertEqual(r.parse(title: "Docs - Google Chrome Beta - Work"), .init(pageTitle: "Docs", profileName: "Work"))
    }

    func testLocalStateParsing() throws {
        // Shape of Chrome's real file; colors are signed ARGB ints.
        let json = """
        {"profile": {"info_cache": {
            "Default": {"name": "Alexander", "profile_highlight_color": -1452801},
            "Profile 3": {"name": "Side Project", "default_avatar_fill_color": -2890755},
            "Profile 4": {"name": ""}
        }}}
        """
        let profiles = ChromeProfileResolver.profiles(fromLocalState: Data(json.utf8))
        XCTAssertEqual(profiles.map(\.name), ["Alexander", "Side Project"])
        // -1452801 = 0xFFE9D4FF → RGB 0xE9D4FF
        XCTAssertEqual(profiles[0].colorRGB, 0xE9D4FF)
        XCTAssertEqual(profiles[1].colorRGB, UInt32(truncatingIfNeeded: Int64(-2890755)) & 0xFFFFFF)
    }

    func testBadLocalStateIsEmpty() {
        XCTAssertTrue(ChromeProfileResolver.profiles(fromLocalState: Data("nope".utf8)).isEmpty)
    }
}

final class TagStoreTests: XCTestCase {
    private var url: URL!

    override func setUp() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("flock-tags-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
    }

    func testMostSpecificWinsPerField() {
        let store = TagStore(fileURL: nil)
        store.set(Tag(name: "Browser", colorRGB: 0x111111), for: .app(bundleID: "com.google.Chrome"))
        store.set(Tag(name: nil, colorRGB: 0x222222), for: .profile(bundleID: "com.google.Chrome", directory: "Default"))
        store.set(Tag(name: "Essay", colorRGB: nil), for: .window(bundleID: "com.google.Chrome", windowID: 7))

        let tag = store.resolve(bundleID: "com.google.Chrome", windowID: 7, profileDirectory: "Default")
        XCTAssertEqual(tag.name, "Essay")         // from the window
        XCTAssertEqual(tag.colorRGB, 0x222222)    // from the profile

        let other = store.resolve(bundleID: "com.google.Chrome", windowID: 8, profileDirectory: "Profile 1")
        XCTAssertEqual(other, Tag(name: "Browser", colorRGB: 0x111111))  // app fallback
    }

    func testPersistsToDisk() {
        TagStore(fileURL: url).set(Tag(name: "Work", colorRGB: 0x0090FF),
                                   for: .profile(bundleID: "com.google.Chrome", directory: "Profile 1"))
        let reloaded = TagStore(fileURL: url)
        XCTAssertEqual(reloaded.tag(for: .profile(bundleID: "com.google.Chrome", directory: "Profile 1"))?.name, "Work")
    }

    func testEmptyTagClears() {
        let store = TagStore(fileURL: nil)
        let scope = TagScope.app(bundleID: "com.apple.Safari")
        store.set(Tag(name: "Web", colorRGB: nil), for: scope)
        store.set(Tag(name: "", colorRGB: nil), for: scope)
        XCTAssertNil(store.tag(for: scope))
    }

    func testWindowTagsFromAnEarlierBootAreDropped() {
        let window = TagScope.window(bundleID: "a", windowID: 5)
        let app = TagScope.app(bundleID: "a")
        let first = TagStore(fileURL: url, bootTime: 1000)
        first.set(Tag(name: "w", colorRGB: nil), for: window)
        first.set(Tag(name: "app", colorRGB: nil), for: app)

        let sameBoot = TagStore(fileURL: url, bootTime: 1000)
        XCTAssertNotNil(sameBoot.tag(for: window))

        let afterReboot = TagStore(fileURL: url, bootTime: 2000)
        XCTAssertNil(afterReboot.tag(for: window))
        XCTAssertEqual(afterReboot.tag(for: app)?.name, "app")
    }

    func testOldFormatLoadsButDropsWindowTags() throws {
        let old = #"{"app:a": {"name": "App"}, "window:a:5": {"name": "W"}}"#
        try Data(old.utf8).write(to: url)
        let store = TagStore(fileURL: url, bootTime: 1)
        XCTAssertEqual(store.tag(for: .app(bundleID: "a"))?.name, "App")
        XCTAssertNil(store.tag(for: .window(bundleID: "a", windowID: 5)))
    }

    func testPruneKeepsLiveWindowsAndNonWindowTags() {
        let store = TagStore(fileURL: nil)
        let live = TagScope.window(bundleID: "a", windowID: 1)
        let dead = TagScope.window(bundleID: "a", windowID: 2)
        let app = TagScope.app(bundleID: "a")
        [live, dead, app].forEach { store.set(Tag(name: "x", colorRGB: nil), for: $0) }
        store.pruneWindowTags(keeping: [live.key])
        XCTAssertNotNil(store.tag(for: live))
        XCTAssertNil(store.tag(for: dead))
        XCTAssertNotNil(store.tag(for: app))
    }
}

final class WindowTitleTests: XCTestCase {
    func testStripsTrailingAppName() {
        XCTAssertEqual(WindowTitle.strippingAppSuffix("main.swift — Xcode", appName: "Xcode"), "main.swift")
        XCTAssertEqual(WindowTitle.strippingAppSuffix("Inbox - Mail", appName: "Mail"), "Inbox")
        XCTAssertEqual(WindowTitle.strippingAppSuffix("Notes – Notes", appName: "Notes"), "Notes")
    }

    func testKeepsTitleThatIsOnlyTheAppName() {
        XCTAssertEqual(WindowTitle.strippingAppSuffix("Messages", appName: "Messages"), "Messages")
        XCTAssertEqual(WindowTitle.strippingAppSuffix(" - Mail", appName: "Mail"), " - Mail")
    }

    func testLeavesOtherDashesAlone() {
        XCTAssertEqual(WindowTitle.strippingAppSuffix("Mail - Draft", appName: "Mail"), "Mail - Draft")
        XCTAssertEqual(WindowTitle.strippingAppSuffix("a - b", appName: ""), "a - b")
    }

    func testSpaceless() {
        XCTAssertTrue(WindowTitle.isSpaceless("IMG_20240101_120000.heic"))
        XCTAssertFalse(WindowTitle.isSpaceless("short.txt"))
        XCTAssertFalse(WindowTitle.isSpaceless("A long title with spaces in it"))
    }

    func testSubtitleRepeatsTitle() {
        XCTAssertTrue(WindowTitle.subtitleRepeatsTitle("Messages", title: "messages"))
        XCTAssertFalse(WindowTitle.subtitleRepeatsTitle("Finder", title: "Downloads"))
    }

    func testFallbackColorIsStableAndInRange() {
        // FNV-1a of "Default" is fixed, so this pins the hash across launches.
        XCTAssertEqual(WindowTitle.fallbackColorIndex(for: "Default", count: 8), 433_860_734 % 8)
        let spread = Set((1...8).map { WindowTitle.fallbackColorIndex(for: "Profile \($0)", count: 8) })
        XCTAssertGreaterThan(spread.count, 1)
    }
}
