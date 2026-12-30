import Combine
import EventDelivery
import XCTest

final class WorkerEventsTests: XCTestCase {
    func testFinishingOneWorkerDoesNotEndAnotherWorkerOrDeliverLateValues() {
        let left = WorkerEvents<String>()
        let right = WorkerEvents<String>()
        var events = [String]()
        let a = left.publisher.sink(receiveCompletion: { _ in events.append("done") },
                                    receiveValue: { events.append("left " + $0) })
        let b = right.publisher.sink { events.append("right " + $0) }
        withExtendedLifetime((a, b)) {
            left.send("1")
            right.send("2")
            left.finish()
            left.send("late")
            right.send("3")
        }
        XCTAssertEqual(events, ["left 1", "right 2", "done", "right 3"])
    }

    @MainActor
    func testOnlyOneContenderCanClaimEachReply() async {
        let reply = Once()
        let timeout = Once()
        let claims = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<128 {
                group.addTask { reply.first() }
            }
            var won = 0
            for await result in group where result { won += 1 }
            return won
        }
        XCTAssertEqual(claims, 1)
        timeout.run {
            XCTAssertFalse(timeout.first(), "The lock must be released before calling out")
        }
        XCTAssertFalse(timeout.first())
    }
}
