import XCTest
@testable import Search

@MainActor
final class HistoryMultiSelectTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testForgetKeysRemovesOnlyThosePages() throws {
        let history = isolatedLibrary().history()
        let one = try XCTUnwrap(URL(string: "https://one.example/"))
        let two = try XCTUnwrap(URL(string: "https://two.example/"))
        let three = try XCTUnwrap(URL(string: "https://three.example/"))
        history.record(one, title: "One")
        history.record(two, title: "Two")
        history.record(three, title: "Three")
        XCTAssertEqual(history.everything().count, 3)

        let oneKey = History.identity(for: one)
        let twoKey = History.identity(for: two)
        history.forget(keys: [oneKey, twoKey])

        let keys = Set(history.everything().map(\.key))
        XCTAssertEqual(keys, [History.identity(for: three)])
    }

    func testForgetEmptyKeysIsNoOp() throws {
        let history = isolatedLibrary().history()
        let page = try XCTUnwrap(URL(string: "https://kept.example/"))
        history.record(page, title: "Kept")
        history.forget(keys: [])
        XCTAssertEqual(history.everything().count, 1)
    }
}