import XCTest
@testable import Search

final class FindRequestsTests: XCTestCase {
    private let tab = UUID()

    private func spec(_ query: String) -> FindRequests.Spec {
        .init(tab: tab, query: query, matchCase: false, wholeWords: false)
    }

    func testWhileOneRequestIsInFlightOnlyTheLastEditSurvives() throws {
        var queue = FindRequests()
        queue.enqueue(spec("h"), newPage: true, forward: true)
        let first = try XCTUnwrap(queue.next())
        for query in ["hi", "his", "history"] {
            queue.enqueue(spec(query), newPage: false, forward: true)
            XCTAssertNil(queue.next())
        }
        XCTAssertTrue(queue.finish(first))
        XCTAssertFalse(queue.isCurrent(first))
        let answer = try XCTUnwrap(queue.next())
        XCTAssertEqual(answer.spec.query, "history")
        XCTAssertEqual(answer.steps, 0)
        XCTAssertTrue(queue.isCurrent(answer))
        XCTAssertTrue(queue.finish(answer))
        XCTAssertFalse(queue.busy)
    }

    func testArrowsAreRelativeToTheRequestAlreadySent() throws {
        var queue = FindRequests()
        let query = spec("find")
        queue.enqueue(query, newPage: true, forward: true)
        let first = try XCTUnwrap(queue.next())
        for forward in [false, false, true, false] {
            queue.enqueue(query, newPage: false, forward: forward)
        }
        XCTAssertTrue(queue.finish(first))
        let back = try XCTUnwrap(queue.next())
        XCTAssertEqual(back.steps, -2)
        queue.enqueue(query, newPage: false, forward: true)
        queue.enqueue(query, newPage: false, forward: false)
        XCTAssertTrue(queue.finish(back))
        XCTAssertNil(queue.next())
        XCTAssertFalse(queue.busy)
    }

    func testSameTextOnANewDocumentDiscardsStepsAndEarlierResults() throws {
        var queue = FindRequests()
        let query = spec("history")
        queue.enqueue(query, newPage: true, forward: true)
        let first = try XCTUnwrap(queue.next())
        queue.enqueue(query, newPage: false, forward: false)
        queue.enqueue(query, newPage: true, forward: true)
        XCTAssertTrue(queue.finish(first))
        XCTAssertFalse(queue.isCurrent(first))
        let current = try XCTUnwrap(queue.next())
        XCTAssertEqual(current.steps, 0)
        XCTAssertGreaterThan(current.generation, first.generation)
        XCTAssertTrue(queue.finish(current))
    }

    func testLateReplyAfterCancelCannotReleaseTheNewSlot() throws {
        var queue = FindRequests()
        let query = spec("again")
        queue.enqueue(query, newPage: true, forward: true)
        let previous = try XCTUnwrap(queue.next())
        queue.reset()
        XCTAssertFalse(queue.busy)
        queue.enqueue(query, newPage: true, forward: true)
        let current = try XCTUnwrap(queue.next())
        XCTAssertFalse(queue.finish(previous))
        XCTAssertFalse(queue.isCurrent(previous))
        XCTAssertTrue(queue.busy)
        XCTAssertTrue(queue.finish(current))
        XCTAssertFalse(queue.finish(current))
        XCTAssertFalse(queue.busy)
    }
}
