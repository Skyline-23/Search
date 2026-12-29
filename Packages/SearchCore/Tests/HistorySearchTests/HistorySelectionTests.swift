import HistorySearch
import XCTest

final class HistorySelectionTests: XCTestCase {
    func testShiftClickSelectsRange() {
        let order = ["a", "b", "c", "d"]
        var selection = HistorySelection(keys: ["b"], anchor: "b")
        selection.check("d", in: order, shift: true)
        XCTAssertEqual(selection.keys, ["b", "c", "d"])
    }

    func testShiftRangeKeepsSelectionsOutsideTheSpan() {
        let order = ["a", "b", "c", "d", "e"]
        var selection = HistorySelection(keys: ["a", "c", "e"], anchor: "c")
        selection.check("e", in: order, shift: true)
        XCTAssertEqual(selection.keys, ["a", "c", "d", "e"])
    }

    func testCommandClickTogglesWithoutClearingOthers() {
        let order = ["a", "b", "c"]
        var selection = HistorySelection(keys: ["a"], anchor: "a")
        selection.check("c", in: order, shift: false)
        XCTAssertEqual(selection.keys, ["a", "c"])
        selection.check("c", in: order, shift: false)
        XCTAssertEqual(selection.keys, ["a"])
    }

    func testTheEarliestSelectionAnchorsAnAdditionalRange() {
        let order = (0..<10_000).map(String.init)
        var selection = HistorySelection(keys: ["9000", "1200", "7200"])
        selection.check("3300", in: order, shift: true)
        XCTAssertEqual(selection.anchor, "1200")
        XCTAssertEqual(selection.keys, Set(order[1200...3300]).union(["9000", "7200"]))
    }

    func testOnlyVisibleKeysRemainSelectedWhenResultsChange() {
        var selection = HistorySelection()
        selection.selectAll(["a", "b", "c"])
        selection.keepVisible(["b", "c", "d"])
        XCTAssertEqual(selection.keys, ["b", "c"])
        selection.check("z", in: ["b", "c", "d"], shift: false)
        XCTAssertEqual(selection.keys, ["b", "c"])
        XCTAssertNil(selection.anchor)
        selection.check("b", in: ["d", "c", "b"], shift: true)
        XCTAssertEqual(selection.anchor, "c")
    }
}
