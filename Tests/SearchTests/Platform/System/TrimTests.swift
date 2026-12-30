import Combine
import os
import XCTest
@testable import Search

final class TrimTests: XCTestCase {
    private final class Heap: ApplicationHeap {
        struct Readings {
            var bytes: UInt64 = 96 << 20
            var checks = 0
            var returns = 0
            var touchedMain = false
        }
        let returned: XCTestExpectation?
        init(returned: XCTestExpectation? = nil) { self.returned = returned }
        let state = OSAllocatedUnfairLock(initialState: Readings())
        func footprint() -> UInt64 {
            state.withLock {
                $0.touchedMain = $0.touchedMain || Thread.isMainThread
                $0.checks += 1
                return $0.bytes
            }
        }
        func giveBackUnusedMemory() {
            state.withLock {
                $0.returns += 1
                $0.bytes = 16 << 20
            }
            returned?.fulfill()
        }
    }

    func testGrowthSinceReliefAndSubscriptionsStayLocalToEachLaunch() {
        let queue = DispatchQueue(label: "trim.tests")
        let signal = PassthroughSubject<Void, Never>()
        let first = Heap(), other = Heap()
        func observe(_ heap: Heap) -> Trim {
            Trim(background: signal.eraseToAnyPublisher(), rulesBuilt: Empty().eraseToAnyPublisher(),
                 heap: heap, queue: queue)
        }
        var owner: Trim? = observe(first)
        weak var lifetime: Trim?
        lifetime = owner
        XCTAssertNotNil(lifetime)
        let second = observe(other)
        defer { withExtendedLifetime(second) {} }
        func check() {
            signal.send()
            queue.sync {}
        }
        check()
        XCTAssertEqual(first.state.withLock { $0.returns }, 1)
        XCTAssertEqual(other.state.withLock { $0.returns }, 1)
        first.state.withLock { $0.bytes = 80 << 20 }
        check()
        XCTAssertEqual(first.state.withLock { $0.returns }, 1)
        first.state.withLock { $0.bytes += 1 }
        check()
        XCTAssertEqual(first.state.withLock { $0.returns }, 2)
        XCTAssertFalse(first.state.withLock { $0.touchedMain })
        let checks = first.state.withLock { $0.checks }
        owner = nil
        XCTAssertNil(lifetime)
        other.state.withLock { $0.bytes = 96 << 20 }
        check()
        XCTAssertEqual(first.state.withLock { $0.checks }, checks)
        XCTAssertEqual(other.state.withLock { $0.returns }, 2)
    }

    func testPendingRuleCheckEndsWithItsSubscription() {
        let queue = DispatchQueue(label: "trim.queued")
        let signal = PassthroughSubject<Void, Never>()
        let settled = expectation(description: "process the rule notification")
        let first = Heap(), second = Heap(returned: settled)
        func observe(_ heap: Heap) -> Trim {
            Trim(background: Empty().eraseToAnyPublisher(), rulesBuilt: signal.eraseToAnyPublisher(),
                 heap: heap, grace: .zero, queue: queue)
        }
        var owner: Trim? = observe(first)
        let next = observe(second)
        defer { withExtendedLifetime(next) {} }

        queue.suspend()
        signal.send()
        withExtendedLifetime(owner) {}
        owner = nil
        queue.resume()
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(first.state.withLock { $0.checks }, 0)
        XCTAssertEqual(second.state.withLock { $0.returns }, 1)
    }
}
