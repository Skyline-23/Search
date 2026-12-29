import AppKit
import XCTest
@testable import Search

/// Profiles in one window, in full screen (idea 670): a window ordered out
/// in full screen keeps its full-screen space, so a profile switch must
/// never order one out while it is still in full screen. Played here with
/// stand-in windows whose full screen turns at once, as macOS's would
/// after its animation; nothing reaches the screen.
@MainActor
final class OneWindowFullScreenTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    func testFromFullScreenTheOneLeavingComesOutFirst() {
        let old = TestFullScreenWindow(true, full: true), next = TestFullScreenWindow(false)
        OneWindow.swap(next, over: old, leaving: { true }, coming: { true })
        XCTAssertEqual(old.turns, [false], "the one leaving came out of full screen")
        XCTAssertFalse(old.shown, "and went out of sight")
        XCTAssertFalse(old.outWhileFull, "never ordered out in full screen")
        XCTAssertEqual(next.turns, [true], "the one coming went into full screen")
        XCTAssertTrue(next.shown && next.full)
    }

    func testInFullScreenTheBrowsersTradeWindows() {
        let old = TestFullScreenWindow(true, full: true), next = TestFullScreenWindow(false)
        var traded = 0
        OneWindow.swap(next, over: old, leaving: { true }, coming: { true }, rehost: { traded += 1 })
        XCTAssertEqual(traded, 1)
        XCTAssertTrue(old.turns.isEmpty && next.turns.isEmpty, "no full-screen animation")
        XCTAssertTrue(old.shown && old.full, "the full-screen window stays")
        XCTAssertFalse(next.shown, "the other stays out of sight")
        XCTAssertFalse(old.outWhileFull)
    }

    func testTheOneLeavingWaitsForItsTurnToEnd() {
        let old = TestFullScreenWindow(true, full: true), next = TestFullScreenWindow(false)
        old.holding = true
        OneWindow.swap(next, over: old, leaving: { true }, coming: { true })
        XCTAssertTrue(old.shown, "still on screen while it comes out")
        XCTAssertFalse(next.shown, "the next waits")
        old.finish()
        XCTAssertFalse(old.shown)
        XCTAssertFalse(old.outWhileFull)
        XCTAssertTrue(next.full && next.shown)
    }

    func testSwitchedBackMidwayLeavesItOnScreen() {
        let old = TestFullScreenWindow(true, full: true), next = TestFullScreenWindow(false)
        old.holding = true
        var back = false
        OneWindow.swap(next, over: old, leaving: { !back }, coming: { !back })
        back = true
        old.finish()
        XCTAssertTrue(old.shown, "the one you came back to stays")
        XCTAssertFalse(next.shown, "the other never came")
        XCTAssertTrue(next.turns.isEmpty)
    }

    func testAThirdSwitchMidwayOnlyPutsItAway() {
        let old = TestFullScreenWindow(true, full: true), next = TestFullScreenWindow(false)
        old.holding = true
        var third = false
        OneWindow.swap(next, over: old, leaving: { true }, coming: { !third })
        third = true
        old.finish()
        XCTAssertFalse(old.shown)
        XCTAssertFalse(old.outWhileFull)
        XCTAssertFalse(next.shown, "the window passed over never comes")
    }

    func testOutOfFullScreenItIsStraightOver() {
        let old = TestFullScreenWindow(true), next = TestFullScreenWindow(false)
        OneWindow.swap(next, over: old, leaving: { true }, coming: { true })
        XCTAssertTrue(old.turns.isEmpty && next.turns.isEmpty, "no full screen involved")
        XCTAssertFalse(old.shown)
        XCTAssertTrue(next.shown)
        XCTAssertEqual(next.frame, old.frame, "at the same place")
    }

    func testAWindowLeftInFullScreenComesOutWhenItReturns() {
        // Tucked in full screen by a build from before idea 670.
        let old = TestFullScreenWindow(true), next = TestFullScreenWindow(false, full: true)
        OneWindow.swap(next, over: old, leaving: { true }, coming: { true })
        XCTAssertEqual(next.turns, [false])
        XCTAssertTrue(next.shown && !next.full)
        XCTAssertFalse(old.shown)
        XCTAssertFalse(old.outWhileFull || next.outWhileFull)
    }
}
