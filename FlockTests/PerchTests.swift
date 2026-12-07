import XCTest

final class RestoreFrameTests: XCTestCase {
    /// A 1728x1117 laptop display in AX space.
    let laptop = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    func testKeepsAFrameThatsOnScreen() {
        let saved = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertEqual(RestoreFrame.frame(saved: saved, visibleFrames: [laptop]), saved)
    }

    func testBringsBackAFrameFromAMissingDisplay() {
        let saved = CGRect(x: 2000, y: 100, width: 800, height: 600)
        let frame = RestoreFrame.frame(saved: saved, visibleFrames: [laptop])
        XCTAssertTrue(laptop.contains(frame))
        XCTAssertEqual(frame.size, saved.size)
    }

    func testShrinksAFrameTooBigForTheDisplay() {
        let saved = CGRect(x: 3000, y: 0, width: 2560, height: 600)
        let frame = RestoreFrame.frame(saved: saved, visibleFrames: [laptop])
        XCTAssertTrue(laptop.contains(frame))
        XCTAssertEqual(frame.width, laptop.width)
        XCTAssertEqual(frame.height, 600)
    }

    func testVisibleFraction() {
        let half = CGRect(x: laptop.maxX - 400, y: 0, width: 800, height: 600)
        XCTAssertEqual(RestoreFrame.visibleFraction(of: half, displays: [laptop]), 0.5, accuracy: 0.001)
        XCTAssertEqual(RestoreFrame.visibleFraction(of: .zero, displays: [laptop]), 0)
    }
}

@MainActor
final class PerchStoreTests: XCTestCase {
    private func perched(_ id: CGWindowID) -> PerchedWindow {
        PerchedWindow(windowID: id, pid: 42, bundleID: "com.example", appName: "Example", title: "Window \(id)")
    }

    private var tempURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("perch-\(UUID().uuidString).json")
    }

    func testAddsAndRemoves() {
        let store = PerchStore(fileURL: nil)
        let first = PerchItem(windows: [perched(1)], focusID: 1)
        store.add(first)
        store.add(PerchItem(windows: [perched(2), perched(3)], focusID: 3))
        XCTAssertTrue(store.isPerched(3))
        XCTAssertEqual(store.item(containing: 2)?.focusID, 3)
        XCTAssertFalse(store.isPerched(4))
        store.remove(first.id)
        XCTAssertEqual(store.items.map(\.windowIDs), [[2, 3]])
        store.removeAll()
        XCTAssertTrue(store.isEmpty)
    }

    func testForgettingOneWindowOfAPairLeavesASingle() {
        let store = PerchStore(fileURL: nil)
        store.add(PerchItem(windows: [perched(1), perched(2)], focusID: 2))
        store.forget(windowID: 2)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items[0].windowIDs, [1])
        XCTAssertEqual(store.items[0].focusID, 1)
        XCTAssertFalse(store.items[0].isPair)
        store.forget(windowID: 1)
        XCTAssertTrue(store.isEmpty)
    }

    func testSavesAndLoadsInTheSameBoot() {
        let url = tempURL
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PerchStore(fileURL: url, bootTime: 100)
        store.add(PerchItem(windows: [perched(7)], focusID: 7))
        let reloaded = PerchStore(fileURL: url, bootTime: 100)
        XCTAssertEqual(reloaded.items, store.items)
    }

    func testDropsItemsFromAnEarlierBoot() {
        let url = tempURL
        defer { try? FileManager.default.removeItem(at: url) }
        PerchStore(fileURL: url, bootTime: 100).add(PerchItem(windows: [perched(7)], focusID: 7))
        XCTAssertTrue(PerchStore(fileURL: url, bootTime: 200).isEmpty)
    }

    func testUpdatesTitles() {
        let store = PerchStore(fileURL: nil)
        store.add(PerchItem(windows: [perched(3)], focusID: 3))
        store.updateTitle("Renamed", windowID: 3)
        XCTAssertEqual(store.items[0].windows[0].title, "Renamed")
    }
}

final class PerchKeyTests: XCTestCase {
    private let ctrlOpt = Shortcut.control | Shortcut.option

    private func logic() -> SwitcherKeyLogic {
        SwitcherKeyLogic(shortcut: .defaultSwitcher, perchShortcut: .defaultPerch)
    }

    func testPerchShortcutFiresOnceAndIsSwallowed() {
        var keys = logic()
        let down = keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt))
        XCTAssertEqual(down, SwitcherKeyLogic.Output(swallow: true, action: .perch))
        // Holding it down doesn't perch again, and the repeats don't type.
        let repeated = keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt, isRepeat: true))
        XCTAssertEqual(repeated, SwitcherKeyLogic.Output(swallow: true, action: nil))
        let up = keys.handle(.keyUp(keyCode: Shortcut.pKeyCode, flags: ctrlOpt))
        XCTAssertTrue(up.swallow)
    }

    func testOtherModifiersDontPerch() {
        var keys = logic()
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt | Shortcut.shift)), .pass)
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: Shortcut.option)), .pass)
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: 0)), .pass)
    }

    func testNoPerchWhileSwitching() {
        var keys = logic()
        _ = keys.handle(.keyDown(keyCode: Shortcut.tabKeyCode, flags: Shortcut.option))
        let output = keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt))
        XCTAssertNotEqual(output.action, .perch)
    }

    func testPerchCanBeTurnedOff() {
        var keys = SwitcherKeyLogic(shortcut: .defaultSwitcher, perchShortcut: nil)
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt)), .pass)
    }
}

final class PerchLayoutTests: XCTestCase {
    func testStringsHangFromUnderTheWoodToTheirTags() {
        let result = PerchLayout.layout(birds: [1, 2, 1, 1], maxLength: 560)
        for bird in result.tiles.flatMap(\.birds) {
            let x = bird.stringTop.x
            let under = BranchArt.undersideY(at: x, length: result.length)
            XCTAssertGreaterThan(under, BranchArt.perchY(at: x, length: result.length))
            XCTAssertLessThan(PerchLayout.artTop + under, bird.badge.minY)
        }
    }

    func testOneCraneStandsOnTheBranch() {
        let result = PerchLayout.layout(birds: [1], maxLength: 560)
        XCTAssertEqual(result.tiles.count, 1)
        XCTAssertEqual(result.overflow, 0)
        XCTAssertNil(result.overflowTag)
        let bird = result.tiles[0].birds[0]
        let keelX = bird.frame.minX + PerchLayout.keel.x * bird.frame.width
        XCTAssertEqual(keelX, BranchArt.firstPerchX(length: result.length), accuracy: 0.01)
        // Its feet are on the wood, and its tag hangs below.
        let feet = bird.frame.minY + PerchLayout.keel.y * bird.frame.height
        XCTAssertEqual(feet, PerchLayout.artTop + BranchArt.perchY(at: keelX, length: result.length), accuracy: 0.01)
        XCTAssertGreaterThan(bird.badge.minY, feet)
        XCTAssertLessThanOrEqual(bird.badge.maxY, PerchLayout.panelHeight)
        XCTAssertGreaterThanOrEqual(bird.frame.minY, -1)
    }

    func testLengthGrowsWithEachCrane() {
        let one = PerchLayout.layout(birds: [1], maxLength: 560).length
        let two = PerchLayout.layout(birds: [1, 1], maxLength: 560).length
        let withPair = PerchLayout.layout(birds: [1, 2], maxLength: 560).length
        XCTAssertEqual(two - one, PerchLayout.singleSize + PerchLayout.gap, accuracy: 1)
        XCTAssertEqual(withPair - two, PerchLayout.tileWidth(birds: 2) - PerchLayout.tileWidth(birds: 1), accuracy: 1)
    }

    func testTilesDontOverlapAndEndBeforeTheEdge() {
        let result = PerchLayout.layout(birds: [1, 2, 1, 1], maxLength: 560)
        for (a, b) in zip(result.tiles, result.tiles.dropFirst()) {
            XCTAssertLessThanOrEqual(a.hitRect.maxX, b.hitRect.minX)
        }
        let lastBird = result.tiles.last!.birds.last!
        XCTAssertLessThanOrEqual(lastBird.frame.maxX + PerchLayout.bareWood, result.length + 0.01)
    }

    func testTooManyFoldIntoACount() {
        let result = PerchLayout.layout(birds: Array(repeating: 1, count: 20), maxLength: 300)
        XCTAssertLessThanOrEqual(result.length, 300)
        XCTAssertEqual(result.tiles.count + result.overflow, 20)
        XCTAssertGreaterThan(result.overflow, 0)
        let tag = try! XCTUnwrap(result.overflowTag)
        XCTAssertGreaterThanOrEqual(tag.minX, result.tiles.last!.hitRect.maxX - 4)
        XCTAssertLessThanOrEqual(tag.maxX, result.length)
    }
}

final class PerchKeyClashTests: XCTestCase {
    func testPerchShortcutSameAsSwitcherNeverPerches() {
        var keys = SwitcherKeyLogic(shortcut: .defaultSwitcher, perchShortcut: .defaultSwitcher)
        let action = keys.handle(.keyDown(keyCode: Shortcut.defaultSwitcher.keyCode,
                                          flags: Shortcut.defaultSwitcher.holdMask)).action
        XCTAssertNotEqual(action, .perch)
    }
}

final class PaperFlightPathTests: XCTestCase {
    private let window = CGRect(x: 200, y: 300, width: 900, height: 600)
    private let crane = CGRect(x: 1600, y: 35, width: 30, height: 30)

    func testItStartsAsTheWindow() {
        let f = PaperFlightPath.frame(at: 0, from: window, to: crane)
        XCTAssertEqual(f.center.x, window.midX, accuracy: 0.01)
        XCTAssertEqual(f.center.y, window.midY, accuracy: 0.01)
        XCTAssertEqual(f.size.width, window.width, accuracy: 0.01)
        XCTAssertEqual(f.size.height, window.height, accuracy: 0.01)
        XCTAssertEqual(f.rotation, 0)
        XCTAssertEqual(f.fold, 0)
        XCTAssertEqual(f.opacity, 0)
        XCTAssertEqual(f.iconOpacity, 1)
    }

    func testItEndsAsASmallDiamondOnTheCraneAndFadesOut() {
        let f = PaperFlightPath.frame(at: 1, from: window, to: crane)
        XCTAssertEqual(f.center.x, crane.minX + crane.width * PaperFlightPath.endCenter.x, accuracy: 0.01)
        XCTAssertEqual(f.center.y, crane.minY + crane.height * PaperFlightPath.endCenter.y, accuracy: 0.01)
        XCTAssertEqual(f.size.width, crane.width * PaperFlightPath.endScale, accuracy: 0.01)
        XCTAssertEqual(f.size.height, f.size.width, accuracy: 0.01)
        XCTAssertEqual(f.rotation, 45, accuracy: 0.01)
        XCTAssertEqual(f.opacity, 0, accuracy: 0.0001)
        XCTAssertEqual(f.iconOpacity, 0, accuracy: 0.0001)
    }

    func testItShowsMidFlightAndShrinksSteadily() {
        var lastWidth = CGFloat.infinity
        for i in 0...100 {
            let f = PaperFlightPath.frame(at: Double(i) / 100, from: window, to: crane)
            XCTAssertLessThanOrEqual(f.size.width, lastWidth + 0.001)
            lastWidth = f.size.width
            XCTAssertTrue((0...1).contains(f.opacity) && (0...1).contains(f.fold) && (0...1).contains(f.paleness))
        }
        XCTAssertGreaterThan(PaperFlightPath.frame(at: 0.5, from: window, to: crane).opacity, 0.9)
    }

    func testTheArcNeverRisesAboveTheCrane() {
        let top = CGRect(x: 0, y: 33, width: 865, height: 992)
        for from in [window, top] {
            for i in 0...100 {
                let f = PaperFlightPath.frame(at: Double(i) / 100, from: from, to: crane)
                XCTAssertGreaterThanOrEqual(f.center.y, crane.minY, "over the menu bar at \(i)")
            }
        }
    }
}
