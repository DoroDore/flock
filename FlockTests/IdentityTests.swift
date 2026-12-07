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

final class IconTintTests: XCTestCase {
    /// An image made of runs of solid pixels: (count, r, g, b, a).
    private func image(_ runs: [(Int, UInt8, UInt8, UInt8, UInt8)]) -> (bytes: [UInt8], width: Int) {
        var bytes: [UInt8] = []
        for (count, r, g, b, a) in runs {
            for _ in 0..<count { bytes += [r, g, b, a] }
        }
        return (bytes, bytes.count / 4)
    }

    private func tint(_ runs: [(Int, UInt8, UInt8, UInt8, UInt8)]) -> UInt32? {
        let img = image(runs)
        return IconTint.dominantColor(rgba: img.bytes, width: img.width, height: 1)
    }

    func testSolidColor() {
        XCTAssertEqual(tint([(100, 0x25, 0xD3, 0x66, 255)]), 0x25D366)
    }

    func testSmallBrightLogoBeatsLargeDarkBackground() {
        // Spotify: mostly black, with a green logo on 20% of the pixels.
        XCTAssertEqual(tint([(80, 0x10, 0x10, 0x10, 255), (20, 0x1E, 0xD7, 0x60, 255)]), 0x1ED760)
    }

    func testWhiteBackgroundIsIgnored() {
        XCTAssertEqual(tint([(70, 255, 255, 255, 255), (30, 0x1E, 0x8C, 0xFF, 255)]), 0x1E8CFF)
    }

    func testTransparentPixelsAreIgnored() {
        XCTAssertEqual(tint([(90, 255, 0, 0, 0), (10, 0x1E, 0x8C, 0xFF, 255)]), 0x1E8CFF)
    }

    func testGreyIconFallsBackToAverage() {
        XCTAssertEqual(tint([(50, 0x80, 0x80, 0x80, 255), (50, 0xA0, 0xA0, 0xA0, 255)]), 0x909090)
    }

    func testSpeckOfColorDoesNotWin() {
        // 1% red anti-aliasing on a grey icon: the plain average, still grey.
        XCTAssertEqual(tint([(99, 0x80, 0x80, 0x80, 255), (1, 255, 0, 0, 255)]), 0x817F7F)
    }

    func testEmptyImage() {
        XCTAssertNil(IconTint.dominantColor(rgba: [], width: 0, height: 0))
        XCTAssertNil(tint([(10, 0, 0, 0, 0)]))
    }
}

final class CraneArtTests: XCTestCase {
    func testFacetsStayInsideTheBox() {
        XCTAssertFalse(CraneArt.facets.isEmpty)
        for facet in CraneArt.facets {
            XCTAssertGreaterThanOrEqual(facet.points.count, 3)
            XCTAssertTrue((-1...1).contains(facet.shade))
            for p in facet.points {
                XCTAssertTrue((0...100).contains(p.x) && (0...100).contains(p.y), "\(p) outside the box")
            }
        }
    }

    func testMidTintsAreUnchanged() {
        let green = CraneArt.displayTint(r: 0x25 / 255.0, g: 0xD3 / 255.0, b: 0x66 / 255.0, darkBackground: false)
        XCTAssertEqual(green.g, 0xD3 / 255.0, accuracy: 0.0001)
        let blue = CraneArt.displayTint(r: 0x1E / 255.0, g: 0x8C / 255.0, b: 1, darkBackground: true)
        XCTAssertEqual(blue.b, 1, accuracy: 0.0001)
    }

    func testPaleTintDarkensOnLightAndBlackLiftsOnDark() {
        let lavender = CraneArt.displayTint(r: 0xE3 / 255.0, g: 0xD7 / 255.0, b: 0xF5 / 255.0, darkBackground: false)
        XCTAssertLessThan(lavender.r, 0xE3 / 255.0)
        let black = CraneArt.displayTint(r: 0.1, g: 0.08, b: 0.08, darkBackground: true)
        XCTAssertGreaterThan(black.r, 0.1)
        // Pale on dark and dark on light already read well: left alone.
        XCTAssertEqual(CraneArt.displayTint(r: 0.9, g: 0.85, b: 0.95, darkBackground: true).r, 0.9, accuracy: 0.0001)
    }
}

final class CraneFoldTests: XCTestCase {
    private let steps = (0...100).map { Double($0) / 100 }

    func testTheFinishedFoldIsTheCraneArt() {
        let pose = CraneFold.pose(1)
        XCTAssertEqual(pose.opacity, 1)
        XCTAssertEqual(pose.facets.count, CraneArt.facets.count)
        for (a, b) in zip(pose.facets, CraneArt.facets) {
            XCTAssertEqual(a.points, b.points)
            XCTAssertEqual(a.shade, b.shade)
        }
    }

    func testTheGroupsMatchTheArt() {
        // CraneFold names facets by index; the art must still have 14, in group order.
        XCTAssertEqual(CraneArt.facets.count, 14)
        XCTAssertEqual(CraneFold.frontWing.upperBound, CraneArt.facets.count - 1)
    }

    func testItStartsInvisibleAndFadesInSteadily() {
        XCTAssertEqual(CraneFold.pose(0).opacity, 0)
        XCTAssertEqual(CraneFold.tag(0).opacity, 0)
        XCTAssertEqual(CraneFold.tag(1).opacity, 1)
        XCTAssertEqual(CraneFold.tag(1).lift, 0)
        var last = -1.0
        for t in steps {
            let opacity = CraneFold.pose(t).opacity
            XCTAssertGreaterThanOrEqual(opacity, last)
            last = opacity
        }
    }

    func testEveryFrameStaysInTheOverdrawBox() {
        // PerchBird leaves a quarter of the crane's size around it.
        for t in steps {
            for facet in CraneFold.pose(t).facets {
                XCTAssertTrue((-1...1).contains(facet.shade))
                for p in facet.points {
                    XCTAssertTrue((-25...125).contains(p.x) && (-25...125).contains(p.y), "\(p) at t=\(t)")
                }
            }
        }
    }

    func testNothingJumpsBetweenFrames() {
        for (t0, t1) in zip(steps, steps.dropFirst()) {
            for (a, b) in zip(CraneFold.pose(t0).facets, CraneFold.pose(t1).facets) {
                for (p, q) in zip(a.points, b.points) {
                    XCTAssertLessThan(hypot(p.x - q.x, p.y - q.y), 4, "jump at t=\(t1)")
                }
            }
        }
    }

    func testReducedMotionOnlyFades() {
        let pose = CraneFold.pose(0.4, reduceMotion: true)
        XCTAssertEqual(pose.opacity, 0.4, accuracy: 0.0001)
        XCTAssertEqual(pose.facets.map(\.points), CraneArt.facets.map(\.points))
        XCTAssertEqual(CraneFold.tag(0.4, reduceMotion: true).lift, 0)
    }
}
