import XCTest

private let opt = Shortcut.option
private let shift = Shortcut.shift
private let cmd = Shortcut.command
private let tab = Shortcut.tabKeyCode

final class SwitcherKeyLogicTests: XCTestCase {
    private func logic(_ shortcut: Shortcut = .defaultSwitcher) -> SwitcherKeyLogic {
        SwitcherKeyLogic(shortcut: shortcut)
    }

    func testOptionTabOpensAndReleaseCommits() {
        var l = logic()
        XCTAssertEqual(l.handle(.flagsChanged(flags: opt)), .pass)
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: opt)),
                       .init(swallow: true, action: .begin(backward: false)))
        XCTAssertTrue(l.isActive)
        XCTAssertEqual(l.handle(.keyUp(keyCode: tab, flags: opt)), .init(swallow: true, action: nil))
        // Releasing Option commits but is NOT swallowed, so apps see it go up.
        XCTAssertEqual(l.handle(.flagsChanged(flags: 0)), .init(swallow: false, action: .commit))
        XCTAssertFalse(l.isActive)
    }

    func testTabAgainCyclesAndShiftTabGoesBack() {
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: opt)).action, .cycle(backward: false))
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: opt | shift)).action, .cycle(backward: true))
        // Releasing Shift alone keeps the switcher open.
        XCTAssertEqual(l.handle(.flagsChanged(flags: opt)), .pass)
        XCTAssertTrue(l.isActive)
    }

    func testShiftOptionTabOpensBackward() {
        var l = logic()
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: opt | shift)).action, .begin(backward: true))
    }

    func testEscapeCancels() {
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        XCTAssertEqual(l.handle(.keyDown(keyCode: Shortcut.escapeKeyCode, flags: opt)),
                       .init(swallow: true, action: .cancel))
        XCTAssertFalse(l.isActive)
        // Esc's key-up is swallowed too, and releasing Option does nothing now.
        XCTAssertTrue(l.handle(.keyUp(keyCode: Shortcut.escapeKeyCode, flags: opt)).swallow)
        XCTAssertEqual(l.handle(.flagsChanged(flags: 0)), .pass)
    }

    func testReturnCommitsAndArrowsCycle() {
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        XCTAssertEqual(l.handle(.keyDown(keyCode: Shortcut.leftArrowKeyCode, flags: opt)).action, .cycle(backward: true))
        XCTAssertEqual(l.handle(.keyDown(keyCode: Shortcut.rightArrowKeyCode, flags: opt)).action, .cycle(backward: false))
        XCTAssertEqual(l.handle(.keyDown(keyCode: Shortcut.returnKeyCode, flags: opt)).action, .commit)
        XCTAssertFalse(l.isActive)
    }

    func testOtherKeysPassWhenClosedAndAreSwallowedWhenOpen() {
        var l = logic()
        let a: UInt16 = 0
        XCTAssertEqual(l.handle(.keyDown(keyCode: a, flags: opt)), .pass)   // Option-A types å as normal
        XCTAssertEqual(l.handle(.keyUp(keyCode: a, flags: opt)), .pass)
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        XCTAssertEqual(l.handle(.keyDown(keyCode: a, flags: opt)), .init(swallow: true, action: nil))
        XCTAssertTrue(l.handle(.keyUp(keyCode: a, flags: opt)).swallow)
    }

    func testWrongModifiersDoNotTrigger() {
        var l = logic()
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: 0)), .pass)        // plain Tab
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: cmd)), .pass)      // Cmd-Tab is Vorssaint's
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: opt | cmd)), .pass)
        XCTAssertFalse(l.isActive)
    }

    func testTabKeyUpAfterReleaseIsStillSwallowed() {
        // Option released before Tab: commit first, then Tab's key-up arrives.
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        XCTAssertEqual(l.handle(.flagsChanged(flags: 0)).action, .commit)
        XCTAssertTrue(l.handle(.keyUp(keyCode: tab, flags: 0)).swallow)
        XCTAssertEqual(l.handle(.keyUp(keyCode: tab, flags: 0)), .pass)
    }

    func testCustomShortcutWithShift() {
        // Cmd-Shift-` : Shift is part of the shortcut, so it can't mean "backward".
        let grave = Shortcut(keyCode: 50, modifiers: cmd | shift, keyLabel: "`")
        var l = logic(grave)
        XCTAssertEqual(l.handle(.keyDown(keyCode: 50, flags: cmd)), .pass)
        XCTAssertEqual(l.handle(.keyDown(keyCode: 50, flags: cmd | shift)).action, .begin(backward: false))
        // Releasing Shift doesn't commit (only Cmd is the hold key).
        XCTAssertEqual(l.handle(.flagsChanged(flags: cmd)), .pass)
        XCTAssertEqual(l.handle(.flagsChanged(flags: 0)).action, .commit)
    }

    func testReleasingOptionBeforeTabDoesNotLeakTabRepeats() {
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: opt, isRepeat: true)).action, .cycle(backward: false))
        XCTAssertEqual(l.handle(.flagsChanged(flags: 0)).action, .commit)
        // Tab is still held: its repeats must not type into the new window...
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: 0, isRepeat: true)), .init(swallow: true, action: nil))
        XCTAssertTrue(l.handle(.keyUp(keyCode: tab, flags: 0)).swallow)
        // ...and once it's up, Tab works normally again.
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: 0)), .pass)
    }

    func testHeldReturnDoesNotRepeatIntoTheNewWindow() {
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        XCTAssertEqual(l.handle(.keyDown(keyCode: Shortcut.returnKeyCode, flags: opt)).action, .commit)
        XCTAssertTrue(l.handle(.keyDown(keyCode: Shortcut.returnKeyCode, flags: opt, isRepeat: true)).swallow)
        XCTAssertTrue(l.handle(.keyDown(keyCode: Shortcut.returnKeyCode, flags: 0, isRepeat: true)).swallow)
    }

    func testRepeatNeverOpensTheSwitcher() {
        // Tab held first, then Option pressed: the repeats aren't the shortcut.
        var l = logic()
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: 0)), .pass)
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: opt, isRepeat: true)), .pass)
        XCTAssertFalse(l.isActive)
    }

    func testHeldTabAfterEscDoesNotReopen() {
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        XCTAssertEqual(l.handle(.keyDown(keyCode: Shortcut.escapeKeyCode, flags: opt)).action, .cancel)
        XCTAssertEqual(l.handle(.keyDown(keyCode: tab, flags: opt, isRepeat: true)), .init(swallow: true, action: nil))
        XCTAssertFalse(l.isActive)
    }

    func testMissedOptionReleaseClosesOnNextKey() {
        // The Option-up was lost (tap disabled): the next plain key ends the
        // stale switch and reaches the app instead of being eaten.
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        XCTAssertEqual(l.handle(.keyDown(keyCode: 0, flags: 0)), .init(swallow: false, action: .cancel))
        XCTAssertFalse(l.isActive)
        XCTAssertEqual(l.handle(.keyDown(keyCode: 1, flags: 0)), .pass)
    }

    func testLostKeyUpDoesNotEatALaterPress() {
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        _ = l.handle(.keyDown(keyCode: 0, flags: opt))   // 'a' swallowed while open
        _ = l.handle(.flagsChanged(flags: 0))             // commit; 'a' key-up never arrives
        XCTAssertEqual(l.handle(.keyDown(keyCode: 0, flags: 0)), .pass)  // fresh press of 'a'
        XCTAssertEqual(l.handle(.keyUp(keyCode: 0, flags: 0)), .pass)    // its key-up passes too
    }

    func testResetClosesWithoutAction() {
        var l = logic()
        _ = l.handle(.keyDown(keyCode: tab, flags: opt))
        l.reset()
        XCTAssertFalse(l.isActive)
        XCTAssertEqual(l.handle(.flagsChanged(flags: 0)), .pass)
    }
}

final class SwitcherSelectionTests: XCTestCase {
    func testForwardStartsOnPreviousWindow() {
        XCTAssertEqual(SwitcherSelection(count: 5, backward: false).index, 1)
    }

    func testBackwardStartsOnOldest() {
        XCTAssertEqual(SwitcherSelection(count: 5, backward: true).index, 4)
    }

    func testForwardStartsOnFirstWhenCurrentWindowIsNotListed() {
        XCTAssertEqual(SwitcherSelection(count: 5, backward: false, currentIsFirst: false).index, 0)
        XCTAssertEqual(SwitcherSelection(count: 5, backward: true, currentIsFirst: false).index, 4)
    }

    func testSingleWindow() {
        var s = SwitcherSelection(count: 1, backward: false)
        XCTAssertEqual(s.index, 0)
        s.move(backward: false)
        XCTAssertEqual(s.index, 0)
    }

    func testWrapsBothWays() {
        var s = SwitcherSelection(count: 3, backward: false)   // 1
        s.move(backward: false)                                // 2
        s.move(backward: false)                                // 0
        XCTAssertEqual(s.index, 0)
        s.move(backward: true)                                 // 2
        XCTAssertEqual(s.index, 2)
    }

    func testSelectIgnoresOutOfRange() {
        var s = SwitcherSelection(count: 3, backward: false)
        s.select(7)
        XCTAssertEqual(s.index, 1)
        s.select(2)
        XCTAssertEqual(s.index, 2)
    }
}

final class ShortcutTests: XCTestCase {
    func testDefaultIsOptionTab() {
        XCTAssertEqual(Shortcut.defaultSwitcher.displayString, "⌥Tab")
        XCTAssertTrue(Shortcut.defaultSwitcher.isValidForSwitcher)
    }

    func testShiftOnlyIsInvalid() {
        XCTAssertFalse(Shortcut(keyCode: 48, modifiers: Shortcut.shift, keyLabel: "Tab").isValidForSwitcher)
    }

    func testSaveAndLoad() {
        let defaults = UserDefaults(suiteName: "FlockTests-\(name)")!
        defaults.removePersistentDomain(forName: "FlockTests-\(name)")
        XCTAssertEqual(Shortcut.loadSwitcher(from: defaults), .defaultSwitcher)
        let custom = Shortcut(keyCode: 50, modifiers: Shortcut.command, keyLabel: "`")
        custom.saveAsSwitcher(to: defaults)
        XCTAssertEqual(Shortcut.loadSwitcher(from: defaults), custom)
    }
}

final class SwitcherEntryTests: XCTestCase {
    func testNoPairsGivesOneCardPerWindow() {
        XCTAssertEqual(SwitcherEntry.build(mruOrder: [3, 1, 2], pairs: []),
                       [.single(3), .single(1), .single(2)])
    }

    func testPairTakesItsMostRecentWindowsPlace() {
        // MRU: 5, 2, 9, 1 with 1+2 tiled (1 on the left). The pair sits where
        // 2 was (more recent than 1), targets 2, and 1 has no card of its own.
        let entries = SwitcherEntry.build(mruOrder: [5, 2, 9, 1], pairs: [WindowPair(left: 1, right: 2)])
        XCTAssertEqual(entries, [.single(5), .pair(target: 2, partner: 1, left: 1, right: 2), .single(9)])
    }

    func testCurrentWindowInPairMakesThePairFirst() {
        let entries = SwitcherEntry.build(mruOrder: [1, 7, 2], pairs: [WindowPair(left: 1, right: 2)])
        XCTAssertEqual(entries.first, .pair(target: 1, partner: 2, left: 1, right: 2))
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first?.focusID, 1)
        XCTAssertEqual(entries.first?.windowIDs, [1, 2])
    }

    func testTwoPairs() {
        let pairs = [WindowPair(left: 1, right: 2), WindowPair(left: 3, right: 4)]
        let entries = SwitcherEntry.build(mruOrder: [4, 1, 3, 2], pairs: pairs)
        XCTAssertEqual(entries, [.pair(target: 4, partner: 3, left: 3, right: 4),
                                 .pair(target: 1, partner: 2, left: 1, right: 2)])
    }

    func testPairWithMissingPartnerFallsBackToSingle() {
        // A stale pair whose partner is gone from the list.
        XCTAssertEqual(SwitcherEntry.build(mruOrder: [1, 5], pairs: [WindowPair(left: 1, right: 2)]),
                       [.single(1), .single(5)])
    }
}
