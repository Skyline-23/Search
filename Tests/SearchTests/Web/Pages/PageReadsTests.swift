import Combine
import XCTest
@testable import Search

@MainActor
final class PageReadsTests: XCTestCase {
    func testImmediateAnswersDoNotAccumulateOrLoseTheirValue() async {
        let reads = OneShotSubscriptions()
        for index in 0..<100 {
            let answer = reads.start(Just(index), cancelled: -1)
            XCTAssertEqual(reads.count, 0)
            let value = await answer.presentedValue
            XCTAssertEqual(value, index)
        }
    }

    func testOutOfOrderRepliesRetireOnlyTheirOwnSubscription() async {
        let reads = OneShotSubscriptions()
        let a = PassthroughSubject<String, Never>()
        let b = PassthroughSubject<String, Never>()
        let first = reads.start(a, cancelled: "gone")
        let second = reads.start(b, cancelled: "gone")
        XCTAssertEqual(reads.count, 2)
        b.send("second")
        b.send("duplicate")
        XCTAssertEqual(reads.count, 1)
        a.send("first")
        XCTAssertEqual(reads.count, 0)
        let left = await first.presentedValue
        let right = await second.presentedValue
        XCTAssertEqual(left, "first")
        XCTAssertEqual(right, "second")
    }

    func testAnEmptyReadCannotLeaveAWaiterSuspended() async {
        let reads = OneShotSubscriptions()
        let answer = reads.start(Empty<Int, Never>(), cancelled: -1)
        let value = await answer.presentedValue
        XCTAssertEqual(value, -1)
        XCTAssertEqual(reads.count, 0)
    }

    func testCompletionCannotTurnIntoCancellationWhenTheLastTokenIsReleased() {
        let reads = OneShotSubscriptions()
        var events = [String]()
        let messages = PassthroughSubject<Int, Never>()
        func listen() {
            reads.observe(messages) { response in
                response.handleEvents(receiveCancel: { events.append("cancel") })
                    .sink(receiveCompletion: { _ in events.append("finished") },
                          receiveValue: { events.append(String($0)) })
            }
        }
        listen()
        messages.send(1)
        XCTAssertEqual(events, ["1", "finished"])
        XCTAssertEqual(reads.count, 0)
        listen()
        reads.cancelAll()
        XCTAssertEqual(events, ["1", "finished", "cancel"])
        listen()
        messages.send(completion: .finished)
        XCTAssertEqual(events, ["1", "finished", "cancel", "finished"])
        XCTAssertEqual(reads.count, 0)
    }

    func testCancellationResolvesWaitersAndDoesNotDeliverLateResults() async {
        let reads = OneShotSubscriptions()
        let messages = PassthroughSubject<Int, Never>()
        var seen = [Int]()
        let result = reads.start(messages, cancelled: -1)
        reads.observe(messages) { $0.sink { seen.append($0) } }
        reads.cancelAll()
        messages.send(3)
        let answer = await result.presentedValue
        XCTAssertEqual(answer, -1)
        XCTAssertEqual(reads.count, 0)
        XCTAssertTrue(seen.isEmpty)
    }
}
