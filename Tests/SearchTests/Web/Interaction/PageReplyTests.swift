import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class PageReplyTests: XCTestCase {
    func testAbandonedQuestionIsDeniedOnce() {
        var calls: [WKPermissionDecision] = []
        var question: PageReply<WKPermissionDecision>? = PageReply(dismissed: .deny) { results in
            results.sink { calls.append($0) }
        }
        XCTAssertNotNil(question)
        XCTAssertTrue(calls.isEmpty)
        question = nil
        XCTAssertEqual(calls, [.deny])
    }

    func testReentrantTeardownDoesNotChangeAnAnswer() {
        var calls: [Int] = []
        var question: PageReply<Int>?
        question = PageReply(dismissed: 0) { results in
            results.sink { value in
                calls.append(value)
                question?.answer(0)
                question = nil
            }
        }
        question?.answer(2)
        XCTAssertEqual(calls, [2])
        XCTAssertNil(question)
    }

    func testEachQuestionEndsItsOwnSubscription() {
        var results = [Int]()
        let first = PageReply(dismissed: -1) { $0.sink { results.append($0) } }
        let second = PageReply(dismissed: -2) { $0.sink { results.append($0) } }
        second.answer(2)
        second.answer(3)
        first.answer(1)
        XCTAssertEqual(results, [2, 1])
    }

    func testAnswerReleasesTheReceiverBeforeItsQuestionGoesAway() {
        final class Receiver {}
        weak var released: Receiver?
        let question = PageReply(dismissed: false) { answers in
            let owner = Receiver()
            released = owner
            return answers.sink { _ in _ = owner }
        }
        XCTAssertNotNil(released)
        question.answer(true)
        XCTAssertNil(released)
    }
}
