import Foundation
import TabPolicy
import XCTest

final class TabPlacementTests: XCTestCase {
    func testEvenPlacesMoveEachHalfStep() {
        let steps: [CGFloat] = [30, 30, 30, 30]
        XCTAssertEqual(TabPlacement.leading(of: 2, in: steps), 60)
        XCTAssertEqual(TabPlacement.slot(at: 30 + 14, carrying: 1, in: steps), 1)
        XCTAssertEqual(TabPlacement.slot(at: 30 + 16, carrying: 1, in: steps), 2)
        XCTAssertEqual(TabPlacement.slot(at: 30 - 16, carrying: 1, in: steps), 0)
        XCTAssertEqual(TabPlacement.slot(at: 500, carrying: 1, in: steps), 3, "no further than the end")
        XCTAssertEqual(TabPlacement.slot(at: -500, carrying: 1, in: steps), 0)
    }

    func testAPairIsPassedAtItsMiddle() {
        // one, a pair (two lines), four: four carried up.
        let steps: [CGFloat] = [30, 58, 30]
        XCTAssertEqual(TabPlacement.slot(at: 88 - 28, carrying: 2, in: steps), 2, "not yet half the pair")
        XCTAssertEqual(TabPlacement.slot(at: 88 - 30, carrying: 2, in: steps), 1)
        // Now above it: back down only past the same middle, so it can't
        // shuttle.
        XCTAssertEqual(TabPlacement.slot(at: 88 - 30, carrying: 1, in: [30, 30, 58]), 1)
        XCTAssertEqual(TabPlacement.slot(at: 88 - 28, carrying: 1, in: [30, 30, 58]), 2)
        // A pair carried down past one tab: the tab's half.
        XCTAssertEqual(TabPlacement.slot(at: 30 + 16, carrying: 1, in: steps), 2)
    }

    func testTheEdgesScrollFasterTheCloserTheHand() {
        // A flipped column 300 tall: its top is its start.
        let frame = CGRect(x: 0, y: 0, width: 200, height: 300)
        func step(_ y: CGFloat, x: CGFloat = 100) -> CGFloat {
            TabPlacement.pull(hand: CGPoint(x: x, y: y), in: frame, vertical: true, flipped: true)
        }
        XCTAssertEqual(step(150), 0, "the middle stays")
        XCTAssertLessThan(step(5), 0, "near the top: up")
        XCTAssertGreaterThan(step(295), 0, "near the bottom: down")
        XCTAssertGreaterThan(step(298), step(270), "faster nearer the edge")
        XCTAssertEqual(step(320), 1, "past the edge: fastest")
        XCTAssertEqual(step(295, x: 250), 0, "out to the side: still")
        // Not flipped: the top is the high edge.
        XCTAssertLessThan(TabPlacement.pull(hand: CGPoint(x: 100, y: 295), in: frame, vertical: true, flipped: false), 0)
        // Across the top: the right end is its end.
        let run = CGRect(x: 0, y: 0, width: 600, height: 30)
        XCTAssertGreaterThan(TabPlacement.pull(hand: CGPoint(x: 590, y: 15), in: run, vertical: false, flipped: false), 0)
        XCTAssertLessThan(TabPlacement.pull(hand: CGPoint(x: 10, y: 15), in: run, vertical: false, flipped: false), 0)
    }

    func testHeldAtBottomOfThirtyRowsWithOneDelayedFrame() {
        let rows = Array(repeating: CGFloat(30), count: 30)
        var drag = TabDragMotion(vertical: true, handY: 326, translation: CGSize(width: 0, height: 8))
        drag.scroll(by: 582)
        let stale = CGSize(width: 0, height: 874)
        let grab: CGFloat = 14
        XCTAssertEqual(TabPlacement.slot(pointer: grab + stale.height, carrying: 0, in: rows), 28)
        drag.scroll(by: 36)
        let travel = drag.translation(stale, handY: 42)
        XCTAssertEqual(TabPlacement.slot(pointer: grab + travel.height, carrying: 0, in: rows), 29)
    }

    func testPointerHonorsTheSplitZoneOnBothSidesOfAPair() {
        let rows: [CGFloat] = [30, 58, 30]
        XCTAssertEqual(TabPlacement.slot(pointer: 73.5, carrying: 0, in: rows), 0)
        XCTAssertEqual(TabPlacement.slot(pointer: 74, carrying: 0, in: rows), 1)
        XCTAssertEqual(TabPlacement.slot(pointer: 44.5, carrying: 2, in: rows), 2)
        XCTAssertEqual(TabPlacement.slot(pointer: 44, carrying: 2, in: rows), 1)
        XCTAssertEqual(TabPlacement.slot(pointer: 400, carrying: 0, in: []), 0)
        XCTAssertEqual(TabPlacement.slot(at: 0, carrying: 3, in: rows), 3)
    }
}
