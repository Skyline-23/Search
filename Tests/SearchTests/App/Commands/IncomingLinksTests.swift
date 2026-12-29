import XCTest
@testable import Search

@MainActor
final class IncomingLinksTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testOnlyTheFirstWindowTakesTheQueuedLinksInTheirOriginalOrder() throws {
        let a = isolatedWindows(), b = isolatedWindows()
        let first = try XCTUnwrap(URL(string: "https://example.test/first"))
        let second = try XCTUnwrap(URL(string: "https://example.test/second"))
        XCTAssertFalse(a.incomingLinks.receive(first))
        XCTAssertTrue(a.incomingLinks.requestFirstScene())
        XCTAssertFalse(a.incomingLinks.receive(second))
        XCTAssertFalse(a.incomingLinks.requestFirstScene())
        XCTAssertFalse(b.incomingLinks.receive(second))
        XCTAssertTrue(b.incomingLinks.requestFirstScene())
        XCTAssertEqual(b.incomingLinks.start(in: b), [second])
        XCTAssertFalse(b.incomingLinks.needsWindow)
        XCTAssertTrue(a.incomingLinks.needsWindow)
        XCTAssertEqual(a.incomingLinks.start(in: a), [first, second])
        XCTAssertEqual(a.incomingLinks.start(in: a), [])
        XCTAssertFalse(a.incomingLinks.requestFirstScene())
    }
}
