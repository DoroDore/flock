import XCTest

final class ParkGeometryTests: XCTestCase {
    /// A 1728x1117 laptop display in AX space.
    let laptop = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    func testParksInTheBottomRightCorner() {
        let origin = ParkGeometry.cornerOrigin(size: CGSize(width: 800, height: 600), display: laptop, otherDisplays: [])
        XCTAssertEqual(origin, CGPoint(x: 1727, y: 1116))
        let parked = CGRect(origin: origin, size: CGSize(width: 800, height: 600))
        XCTAssertLessThan(ParkGeometry.visibleFraction(of: parked, displays: [laptop]), 0.01)
    }

    func testUsesBottomLeftWhenADisplayIsToTheRight() {
        // Taller than the laptop, so the bottom-right corner would land on it.
        let external = CGRect(x: 1728, y: -200, width: 2560, height: 1440)
        let size = CGSize(width: 800, height: 600)
        let origin = ParkGeometry.cornerOrigin(size: size, display: laptop, otherDisplays: [external])
        XCTAssertEqual(origin, CGPoint(x: -799, y: 1116))
        XCTAssertLessThan(ParkGeometry.visibleFraction(of: CGRect(origin: origin, size: size),
                                                       displays: [laptop, external]), 0.01)
    }

    func testKeepsBottomRightWhenTheDisplayToTheRightEndsHigher() {
        // Even pulled back up by macOS (about 150pt showing), the window
        // stays below the external's bottom edge: nothing overlaps.
        let external = CGRect(x: 1728, y: 0, width: 1600, height: 900)
        let origin = ParkGeometry.cornerOrigin(size: CGSize(width: 800, height: 600), display: laptop,
                                               otherDisplays: [external])
        XCTAssertEqual(origin, CGPoint(x: 1727, y: 1116))
    }

    func testAvoidsADisplayMacOSWouldPullTheWindowOnto() {
        // The corner itself is below this display, but macOS pulls the window
        // up to y = 967, inside it. Bottom-left first, bottom-right second.
        let external = CGRect(x: 1728, y: 0, width: 1920, height: 1080)
        let size = CGSize(width: 800, height: 600)
        let origins = ParkGeometry.cornerOrigins(size: size, display: laptop, otherDisplays: [external])
        XCTAssertEqual(origins, [CGPoint(x: -799, y: 1116), CGPoint(x: 1727, y: 1116)])
    }

    func testCornerOriginsPreferBottomRightOnATie() {
        let origins = ParkGeometry.cornerOrigins(size: CGSize(width: 800, height: 600), display: laptop,
                                                 otherDisplays: [])
        XCTAssertEqual(origins, [CGPoint(x: 1727, y: 1116), CGPoint(x: -799, y: 1116)])
    }

    func testDisplayForFrame() {
        let external = CGRect(x: 1728, y: 0, width: 1920, height: 1080)
        let onExternal = CGRect(x: 2000, y: 100, width: 600, height: 400)
        XCTAssertEqual(ParkGeometry.display(for: onExternal, displays: [laptop, external]), external)
        // Off every display: the nearest one.
        let lost = CGRect(x: -900, y: 200, width: 300, height: 300)
        XCTAssertEqual(ParkGeometry.display(for: lost, displays: [laptop, external]), laptop)
    }

    func testRestoreKeepsAFrameThatStillFits() {
        let saved = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertEqual(ParkGeometry.restoreFrame(saved: saved, visibleFrames: [laptop]), saved)
    }

    func testRestoreMovesAFrameWhoseDisplayIsGone() {
        // Was on an external display that has since been unplugged.
        let saved = CGRect(x: 2000, y: 100, width: 2400, height: 600)
        let frame = ParkGeometry.restoreFrame(saved: saved, visibleFrames: [laptop])
        XCTAssertTrue(laptop.contains(frame))
        XCTAssertEqual(frame.width, laptop.width)
        XCTAssertEqual(frame.height, 600)
    }
}

@MainActor
final class PerchStoreTests: XCTestCase {
    private func parked(_ id: CGWindowID) -> ParkedWindow {
        ParkedWindow(windowID: id, pid: 42, bundleID: "com.example", appName: "Example",
                     title: "Window \(id)", frame: CGRect(x: 0, y: 0, width: 100, height: 100), method: .corner)
    }

    private var tempURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("perch-\(UUID().uuidString).json")
    }

    func testForgettingOneWindowOfAPairLeavesASingle() {
        let store = PerchStore(fileURL: nil)
        store.add(PerchItem(windows: [parked(1), parked(2)], focusID: 2))
        store.forget(windowID: 2)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items[0].windowIDs, [1])
        XCTAssertEqual(store.items[0].focusID, 1)
        store.forget(windowID: 1)
        XCTAssertTrue(store.isEmpty)
    }

    func testSavesAndLoadsInTheSameBoot() {
        let url = tempURL
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PerchStore(fileURL: url, bootTime: 100)
        store.add(PerchItem(windows: [parked(7)], focusID: 7))
        let reloaded = PerchStore(fileURL: url, bootTime: 100)
        XCTAssertEqual(reloaded.items, store.items)
    }

    func testDropsItemsFromAnEarlierBoot() {
        let url = tempURL
        defer { try? FileManager.default.removeItem(at: url) }
        PerchStore(fileURL: url, bootTime: 100).add(PerchItem(windows: [parked(7)], focusID: 7))
        XCTAssertTrue(PerchStore(fileURL: url, bootTime: 200).isEmpty)
    }

    func testEarlierBootItemsBecomeRescues() {
        let url = tempURL
        defer { try? FileManager.default.removeItem(at: url) }
        var minimized = parked(8)
        minimized.method = .minimize
        PerchStore(fileURL: url, bootTime: 100).add(PerchItem(windows: [parked(7), minimized], focusID: 7))
        let store = PerchStore(fileURL: url, bootTime: 200)
        // Only the corner-parked one: a minimized window reopens in the Dock.
        XCTAssertEqual(store.rescues.count, 1)
        XCTAssertEqual(store.rescues.first?.title, "Window 7")
        XCTAssertTrue(store.hasRescues(for: "com.example"))
    }

    func testRescuesExpire() {
        let url = tempURL
        defer { try? FileManager.default.removeItem(at: url) }
        let then = Date(timeIntervalSince1970: 1_000_000)
        PerchStore(fileURL: url, bootTime: 100).addRescue(for: parked(1), parkedSize: CGSize(width: 100, height: 100),
                                                          now: then)
        XCTAssertEqual(PerchStore(fileURL: url, bootTime: 100, now: then.addingTimeInterval(3600)).rescues.count, 1)
        XCTAssertTrue(PerchStore(fileURL: url, bootTime: 100,
                                 now: then.addingTimeInterval(PerchStore.rescueLifetime + 1)).rescues.isEmpty)
    }

    func testTakeRescueMatchesSizeAndPrefersTitle() {
        let store = PerchStore(fileURL: nil)
        let size = CGSize(width: 100, height: 100)
        store.addRescue(for: parked(1), parkedSize: size)
        store.addRescue(for: parked(2), parkedSize: size)
        XCTAssertNil(store.takeRescue(bundleID: "com.example", size: CGSize(width: 300, height: 100), title: "Window 2"))
        XCTAssertNil(store.takeRescue(bundleID: "com.other", size: size, title: "Window 2"))
        XCTAssertEqual(store.takeRescue(bundleID: "com.example", size: CGSize(width: 101, height: 99),
                                        title: "Window 2")?.title, "Window 2")
        XCTAssertEqual(store.takeRescue(bundleID: "com.example", size: size, title: "Other")?.title, "Window 1")
        XCTAssertFalse(store.hasRescues(for: "com.example"))
    }

    func testReplaceKeepsThePlace() {
        let store = PerchStore(fileURL: nil)
        let first = PerchItem(windows: [parked(1)], focusID: 1)
        store.add(first)
        store.add(PerchItem(windows: [parked(2)], focusID: 2))
        store.replace(PerchItem(id: first.id, windows: [parked(1), parked(3)], focusID: 3))
        XCTAssertEqual(store.items.map(\.windowIDs), [[1, 3], [2]])
        XCTAssertEqual(store.items[0].focusID, 3)
    }

    func testUpdateMethod() {
        let store = PerchStore(fileURL: nil)
        store.add(PerchItem(windows: [parked(1), parked(2)], focusID: 1))
        store.updateMethod(.minimize, windowID: 2)
        XCTAssertEqual(store.items[0].windows.map(\.method), [.corner, .minimize])
    }

    func testUpdatesTitles() {
        let store = PerchStore(fileURL: nil)
        store.add(PerchItem(windows: [parked(3)], focusID: 3))
        store.updateTitle("Renamed", windowID: 3)
        XCTAssertEqual(store.items[0].windows[0].title, "Renamed")
    }
}

final class ParkKeyTests: XCTestCase {
    private let ctrlOpt = Shortcut.control | Shortcut.option

    private func logic() -> SwitcherKeyLogic {
        SwitcherKeyLogic(shortcut: .defaultSwitcher, parkShortcut: .defaultPark)
    }

    func testParkShortcutFiresOnceAndIsSwallowed() {
        var keys = logic()
        let down = keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt))
        XCTAssertEqual(down, SwitcherKeyLogic.Output(swallow: true, action: .park))
        // Holding it down doesn't park again, and the repeats don't type.
        let repeated = keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt, isRepeat: true))
        XCTAssertEqual(repeated, SwitcherKeyLogic.Output(swallow: true, action: nil))
        let up = keys.handle(.keyUp(keyCode: Shortcut.pKeyCode, flags: ctrlOpt))
        XCTAssertTrue(up.swallow)
    }

    func testOtherModifiersDontPark() {
        var keys = logic()
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt | Shortcut.shift)), .pass)
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: Shortcut.option)), .pass)
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: 0)), .pass)
    }

    func testNoParkWhileSwitching() {
        var keys = logic()
        _ = keys.handle(.keyDown(keyCode: Shortcut.tabKeyCode, flags: Shortcut.option))
        let output = keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt))
        XCTAssertNotEqual(output.action, .park)
    }

    func testParkCanBeTurnedOff() {
        var keys = SwitcherKeyLogic(shortcut: .defaultSwitcher, parkShortcut: nil)
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOpt)), .pass)
    }
}

final class RestoreKeyTests: XCTestCase {
    private let ctrlOptShift = Shortcut.control | Shortcut.option | Shortcut.shift

    private func logic() -> SwitcherKeyLogic {
        SwitcherKeyLogic(shortcut: .defaultSwitcher, parkShortcut: .defaultPark, restoreShortcut: .defaultRestore)
    }

    func testRestoreShortcutFiresOnceAndIsSwallowed() {
        var keys = logic()
        let down = keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOptShift))
        XCTAssertEqual(down, SwitcherKeyLogic.Output(swallow: true, action: .restoreLast))
        let repeated = keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOptShift, isRepeat: true))
        XCTAssertEqual(repeated, SwitcherKeyLogic.Output(swallow: true, action: nil))
        XCTAssertTrue(keys.handle(.keyUp(keyCode: Shortcut.pKeyCode, flags: ctrlOptShift)).swallow)
    }

    func testParkAndRestoreDontMixUp() {
        var keys = logic()
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: Shortcut.control | Shortcut.option)).action,
                       .park)
        _ = keys.handle(.keyUp(keyCode: Shortcut.pKeyCode, flags: 0))
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOptShift)).action, .restoreLast)
    }

    func testParkWinsWhenBothAreTheSame() {
        var keys = SwitcherKeyLogic(shortcut: .defaultSwitcher, parkShortcut: .defaultPark,
                                    restoreShortcut: .defaultPark)
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: Shortcut.control | Shortcut.option)).action,
                       .park)
    }

    func testNoRestoreWhileSwitching() {
        var keys = logic()
        _ = keys.handle(.keyDown(keyCode: Shortcut.tabKeyCode, flags: Shortcut.option))
        XCTAssertNotEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOptShift)).action, .restoreLast)
    }

    func testRestoreCanBeTurnedOff() {
        var keys = SwitcherKeyLogic(shortcut: .defaultSwitcher, parkShortcut: .defaultPark, restoreShortcut: nil)
        XCTAssertEqual(keys.handle(.keyDown(keyCode: Shortcut.pKeyCode, flags: ctrlOptShift)), .pass)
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

final class ParkKeyClashTests: XCTestCase {
    func testParkShortcutSameAsSwitcherNeverParks() {
        var keys = SwitcherKeyLogic(shortcut: .defaultSwitcher, parkShortcut: .defaultSwitcher)
        let action = keys.handle(.keyDown(keyCode: Shortcut.defaultSwitcher.keyCode,
                                          flags: Shortcut.defaultSwitcher.holdMask)).action
        XCTAssertNotEqual(action, .park)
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
