import XCTest

final class PairDetectorTests: XCTestCase {
    /// A 1512x982 display with a 33pt menu bar, in AX space (top-left origin).
    let laptop = CGRect(x: 0, y: 33, width: 1512, height: 949)

    private func win(_ id: CGWindowID, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> PairDetector.Window {
        PairDetector.Window(id: id, frame: CGRect(x: x, y: y, width: w, height: h))
    }

    func testExactHalvesPair() {
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 756, 949), win(2, 756, 33, 756, 949)],
            screens: [laptop])
        XCTAssertEqual(pairs, [WindowPair(left: 1, right: 2)])
    }

    func testLeftRightOrderIsByPositionNotMRU() {
        let pairs = PairDetector.detectPairs(
            windows: [win(2, 756, 33, 756, 949), win(1, 0, 33, 756, 949)],
            screens: [laptop])
        XCTAssertEqual(pairs, [WindowPair(left: 1, right: 2)])
    }

    func testUnevenSplitPairs() {
        // 60/40 after dragging the macOS 15 divider.
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 907, 949), win(2, 907, 33, 605, 949)],
            screens: [laptop])
        XCTAssertEqual(pairs.count, 1)
    }

    func testTilingMarginsPair() {
        // "Tiled windows have margins": inset 8pt from edges, 8pt gap between.
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 8, 41, 744, 933), win(2, 760, 41, 744, 933)],
            screens: [laptop])
        XCTAssertEqual(pairs.count, 1)
    }

    func testNotFullHeightDoesNotPair() {
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 756, 600), win(2, 756, 33, 756, 949)],
            screens: [laptop])
        XCTAssertTrue(pairs.isEmpty)
    }

    func testBigGapDoesNotPair() {
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 600, 949), win(2, 912, 33, 600, 949)],
            screens: [laptop])
        XCTAssertTrue(pairs.isEmpty)
    }

    func testMaximizedWindowDoesNotPair() {
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 1512, 949), win(2, 756, 33, 756, 949)],
            screens: [laptop])
        XCTAssertTrue(pairs.isEmpty)
    }

    func testTwoLeftWindowsDoNotPair() {
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 756, 949), win(2, 0, 33, 756, 949)],
            screens: [laptop])
        XCTAssertTrue(pairs.isEmpty)
    }

    func testMostRecentWindowsWinWhenTilesAreStacked() {
        // Window 3 is an older left tile hidden behind window 1.
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 756, 949), win(2, 756, 33, 756, 949), win(3, 0, 33, 756, 949)],
            screens: [laptop])
        XCTAssertEqual(pairs, [WindowPair(left: 1, right: 2)])
    }

    func testEstablishedPairsSurviveStackedTiles() {
        // Pairs 1+2 and 3+4 are stacked on the same halves. Any left/right
        // combination fits the geometry, so the previous pairing must win
        // even when MRU order would suggest 1+4 and 3+2.
        let windows = [win(1, 0, 33, 756, 949), win(4, 756, 33, 756, 949),
                       win(3, 0, 33, 756, 949), win(2, 756, 33, 756, 949)]
        let previous = [WindowPair(left: 1, right: 2), WindowPair(left: 3, right: 4)]
        let pairs = PairDetector.detectPairs(windows: windows, screens: [laptop], previous: previous)
        XCTAssertEqual(Set(pairs), Set(previous))
    }

    func testNewWindowTiledOverAHalfTakesItOver() {
        // 1|2 were paired. Window 3 is newly tiled on the right, covering 2.
        let pairs = PairDetector.detectPairs(
            windows: [win(3, 756, 33, 756, 949), win(1, 0, 33, 756, 949), win(2, 756, 33, 756, 949)],
            screens: [laptop], previous: [WindowPair(left: 1, right: 2)])
        XCTAssertEqual(pairs, [WindowPair(left: 1, right: 3)])
    }

    func testNewWindowOverStackedPairsOnlyReplacesTheTopOne() {
        // Pairs 1|2 (on top) and 3|4 (behind). New window 5 tiled on the
        // right covers 2. Expect 1+5, and 3+4 untouched.
        let windows = [win(5, 756, 33, 756, 949), win(1, 0, 33, 756, 949), win(2, 756, 33, 756, 949),
                       win(3, 0, 33, 756, 949), win(4, 756, 33, 756, 949)]
        let previous = [WindowPair(left: 1, right: 2), WindowPair(left: 3, right: 4)]
        let pairs = PairDetector.detectPairs(windows: windows, screens: [laptop], previous: previous)
        XCTAssertEqual(Set(pairs), [WindowPair(left: 1, right: 5), WindowPair(left: 3, right: 4)])
    }

    func testOlderUnpairedWindowDoesNotBreakAPair() {
        // Window 3 sits behind on the right but is older than 2: keep 1+2.
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 756, 949), win(2, 756, 33, 756, 949), win(3, 756, 33, 756, 949)],
            screens: [laptop], previous: [WindowPair(left: 1, right: 2)])
        XCTAssertEqual(pairs, [WindowPair(left: 1, right: 2)])
    }

    func testPreviousPairThatNoLongerFitsIsDropped() {
        // 2 was resized to a third of the height: 1+2 no longer fits, and 1
        // pairs with the next-best window instead.
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 756, 949), win(2, 756, 33, 756, 300), win(3, 756, 33, 756, 949)],
            screens: [laptop], previous: [WindowPair(left: 1, right: 2)])
        XCTAssertEqual(pairs, [WindowPair(left: 1, right: 3)])
    }

    func testTwoPairsOnTwoDisplays() {
        // External 1920x1080 display to the LEFT of and above the laptop,
        // so its AX coordinates are negative in both x and y.
        let external = CGRect(x: -1920, y: -1080 + 25, width: 1920, height: 1055)
        let pairs = PairDetector.detectPairs(
            windows: [
                win(1, 0, 33, 756, 949), win(2, 756, 33, 756, 949),
                win(3, -1920, -1055, 960, 1055), win(4, -960, -1055, 960, 1055),
            ],
            screens: [laptop, external])
        XCTAssertEqual(Set(pairs), [WindowPair(left: 1, right: 2), WindowPair(left: 3, right: 4)])
    }

    func testWindowsOnDifferentDisplaysDoNotPair() {
        let external = CGRect(x: 1512, y: 0, width: 1920, height: 1055)
        // Left half of the laptop + right half of the external.
        let pairs = PairDetector.detectPairs(
            windows: [win(1, 0, 33, 756, 949), win(2, 2472, 0, 960, 1055)],
            screens: [laptop, external])
        XCTAssertTrue(pairs.isEmpty)
    }

    func testPartner() {
        let pair = WindowPair(left: 1, right: 2)
        XCTAssertEqual(pair.partner(of: 1), 2)
        XCTAssertEqual(pair.partner(of: 2), 1)
        XCTAssertNil(pair.partner(of: 3))
    }
}

final class ScreenGeometryTests: XCTestCase {
    func testFlipPrimaryScreen() {
        // A 1512x982 primary display; Cocoa visibleFrame excludes a 33pt menu bar at the top.
        let cocoa = CGRect(x: 0, y: 0, width: 1512, height: 949)
        let ax = ScreenGeometry.flip(cocoa, primaryScreenHeight: 982)
        XCTAssertEqual(ax, CGRect(x: 0, y: 33, width: 1512, height: 949))
    }

    func testFlipDisplayAbovePrimary() {
        // A display above the primary has positive Cocoa y and negative AX y.
        let cocoa = CGRect(x: -200, y: 982, width: 1920, height: 1080)
        let ax = ScreenGeometry.flip(cocoa, primaryScreenHeight: 982)
        XCTAssertEqual(ax, CGRect(x: -200, y: -1080, width: 1920, height: 1080))
    }

    func testFlipIsItsOwnInverse() {
        let rect = CGRect(x: 37, y: -400, width: 812, height: 300)
        let twice = ScreenGeometry.flip(ScreenGeometry.flip(rect, primaryScreenHeight: 1117),
                                        primaryScreenHeight: 1117)
        XCTAssertEqual(twice, rect)
    }
}
