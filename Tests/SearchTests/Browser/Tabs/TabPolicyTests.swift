import XCTest
@testable import Search

final class TabPolicyTests: XCTestCase {
    func testMovingInsideAndBetweenSplitsOnlyLeavesOneCardPerGroup() {
        let ids = (0..<6).map { _ in UUID() }
        let splits = [TabSplit(tabs: Array(ids[0...2]), focused: ids[0]),
                      TabSplit(tabs: Array(ids[3...4]), focused: ids[3])]
        let inside = TabFocusChange(from: ids[0], to: ids[1], splits: splits)
        XCTAssertEqual(inside.focusIndex, 0)
        XCTAssertTrue(inside.staysInSplit)
        XCTAssertNil(inside.departure)
        XCTAssertEqual(inside.otherPanes, [])
        let cross = TabFocusChange(from: ids[2], to: ids[4], splits: splits)
        XCTAssertEqual(cross.destination, ids[3])
        XCTAssertEqual(cross.departure, ids[0])
        XCTAssertEqual(cross.otherPanes, [ids[0], ids[1]])
        XCTAssertEqual(cross.focusIndex, 1)
        let disabled = TabFocusChange(from: ids[2], to: ids[4], splits: [])
        XCTAssertEqual(disabled.destination, ids[4])
        XCTAssertEqual(disabled.departure, ids[2])
        XCTAssertNil(disabled.focusIndex)
        let exit = TabFocusChange(from: ids[1], to: nil, splits: splits)
        XCTAssertEqual(exit.departure, ids[0])
        XCTAssertNil(exit.destination)
        XCTAssertNil(exit.focusIndex)
    }
}
