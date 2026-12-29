import XCTest
@testable import Search

final class TabPolicyTests: XCTestCase {
    func testParkedTabsCountForRecencyWithoutBeingSelectableInThisRow() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        var recency = TabRecency()
        let first = TabDirectory(row: [a, b], parked: [b, c])
        XCTAssertEqual(first.position(of: b), 1)
        XCTAssertNil(first.position(of: c))
        XCTAssertTrue(first.contains(c))
        recency.leave(c, revision: first.revision, alive: first.contains)
        recency.leave(b, revision: first.revision, alive: first.contains)
        recency.openedBehind(d)
        recency.leave(a, revision: first.revision, alive: first.contains)
        XCTAssertEqual(recency.recent, [a, b, c])
        let next = TabDirectory(row: [a, c], parked: [])
        recency.leave(a, revision: next.revision, alive: next.contains)
        XCTAssertEqual(recency.recent, [a, c])
        XCTAssertEqual(recency.cards(row: [a, c, b, d], current: c, behindFirst: true, limit: 4), [c, a, b, d])
    }

    /// Replay the previous ordering rules over edits, background opens,
    /// returns to a parked row and visits. Catch stale membership even if
    /// the departed ID has already left the row.
    func testOrderMatchesTheOriginalRulesThroughMixedChanges() {
        let ids = (0..<61).map { _ in UUID() }
        var order = TabRecency(), recent: [UUID] = [], used: [UUID] = []
        var live = Set(ids)
        var stamp = UUID()
        for step in 0..<2_000 {
            let id = ids[(step * 23) % ids.count]
            if step.isMultiple(of: 7) {
                let changed = ids[(step * 13) % ids.count]
                if live.remove(changed) == nil { live.insert(changed) }
                stamp = UUID()
            }
            if step.isMultiple(of: 3) {
                order.openedBehind(id)
                used = [id] + used.filter { $0 != id }
            } else {
                order.leave(id, revision: stamp, alive: live.contains)
                recent = [id] + recent.filter { $0 != id && live.contains($0) }
                used = [id] + used.filter { $0 != id && live.contains($0) }
            }
            XCTAssertEqual(order.recent, recent)
            let row = Array(ids.prefix((step % ids.count) + 1))
            let valid = Set(row)
            let first = step.isMultiple(of: 2)
            var expected: [UUID] = []
            if valid.contains(id) { expected.append(id) }
            if !first, let back = recent.first(where: { $0 != id && valid.contains($0) }) {
                expected.append(back)
            }
            for candidate in used + row where valid.contains(candidate) && !expected.contains(candidate) {
                expected.append(candidate)
                if expected.count == 10 { break }
            }
            XCTAssertEqual(order.cards(row: row, current: id, behindFirst: first, limit: 10), expected)
        }
    }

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
