import Combine
import ExtensionRelay
import Foundation
import XCTest

@MainActor
final class ExtensionBodyTests: XCTestCase {
    func testConcurrentFetchesSendOnlyTheirOwnPartsInOrder() {
        let first = ExtensionBody(), second = ExtensionBody()
        let done = expectation(description: "Both streams finished")
        done.expectedFulfillmentCount = 2
        var left = [ExtensionBody.Part](), right = [ExtensionBody.Part]()
        let a = first.parts.sink(receiveCompletion: { _ in done.fulfill() }, receiveValue: { left.append($0) })
        let b = second.parts.sink(receiveCompletion: { _ in done.fulfill() }, receiveValue: { right.append($0) })
        let payloads = (0..<256).map { Data(repeating: UInt8($0), count: 1 + $0 * 3) }
        DispatchQueue.global().async {
            for data in payloads { first.receive(data) }
            first.finish(success: true)
            first.receive(Data([1]))
        }
        DispatchQueue.global().async {
            second.receive(Data([0, 1, 2]))
            second.finish(success: false)
        }
        withExtendedLifetime((a, b)) { wait(for: [done], timeout: 5) }
        XCTAssertEqual(left, payloads.map { .chunk($0.base64EncodedString()) } + [.finished])
        XCTAssertEqual(right, [.chunk("AAEC"), .failed])
    }

    func testDisconnectCancelsPendingPortDeliveries() {
        let body = ExtensionBody()
        let done = expectation(description: "Queue drained")
        var parts = [ExtensionBody.Part]()
        let port = body.parts.sink { parts.append($0) }
        body.receive(Data([42]))
        port.cancel()
        let drain = body.parts.sink(receiveCompletion: { _ in done.fulfill() }, receiveValue: { _ in })
        body.finish(success: true)
        withExtendedLifetime(drain) { wait(for: [done], timeout: 5) }
        XCTAssertTrue(parts.isEmpty)
    }
}
