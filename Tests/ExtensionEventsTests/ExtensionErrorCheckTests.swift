import Combine
import ExtensionEvents
import Foundation
import XCTest

final class ExtensionErrorCheckTests: XCTestCase {
    func testAnErrorStormSchedulesOnlyOneReadAtATime() {
        let center = NotificationCenter()
        let name = Notification.Name("worker")
        let context = NSObject()
        let ticks = PassthroughSubject<Void, Never>()
        var scheduled = 0
        var reads = 0
        let delay = ticks.handleEvents(receiveSubscription: { _ in scheduled += 1 })
        let watch = ExtensionErrorChecks.checks(for: context, named: name, in: center, after: delay)
            .sink { reads += 1 }
        defer { watch.cancel() }

        center.post(name: name, object: NSObject())
        XCTAssertEqual(scheduled, 0)
        for _ in 0..<10_000 { center.post(name: name, object: context) }
        XCTAssertEqual(scheduled, 1)
        XCTAssertEqual(reads, 0)
        ticks.send()
        ticks.send()
        XCTAssertEqual(scheduled, 1)
        XCTAssertEqual(reads, 1)
        center.post(name: name, object: context)
        XCTAssertEqual(scheduled, 2)
        ticks.send()
        XCTAssertEqual(reads, 2)
    }

    func testReloadOfTheSameContextCanScheduleItsOwnFirstError() {
        let center = NotificationCenter()
        let name = Notification.Name("worker")
        let context = NSObject()
        let before = PassthroughSubject<Void, Never>()
        let after = PassthroughSubject<Void, Never>()
        let old = ExtensionErrorChecks.checks(for: context, named: name, in: center, after: before)
            .sink { XCTFail("read an error from an unloaded extension") }
        center.post(name: name, object: context)
        old.cancel()
        var reads = 0
        let fresh = ExtensionErrorChecks.checks(for: context, named: name, in: center, after: after)
            .sink { reads += 1 }
        defer { fresh.cancel() }

        center.post(name: name, object: context)
        before.send()
        XCTAssertEqual(reads, 0)
        after.send()
        XCTAssertEqual(reads, 1)
    }

    func testTwoContextsHaveIndependentDeadlinesAndCancellation() {
        let center = NotificationCenter()
        let name = Notification.Name("worker")
        let a = NSObject(), b = NSObject()
        let ticks = PassthroughSubject<Void, Never>()
        var reads = [String]()
        let first = ExtensionErrorChecks.checks(for: a, named: name, in: center, after: ticks)
            .sink { reads.append("a") }
        let second = ExtensionErrorChecks.checks(for: b, named: name, in: center, after: ticks)
            .sink { reads.append("b") }
        defer { second.cancel() }

        center.post(name: name, object: a)
        center.post(name: name, object: b)
        ticks.send()
        XCTAssertEqual(reads.sorted(), ["a", "b"])
        first.cancel()
        center.post(name: name, object: a)
        center.post(name: name, object: b)
        ticks.send()
        XCTAssertEqual(reads.suffix(1), ["b"])
        XCTAssertEqual(reads.count, 3)
    }
}
