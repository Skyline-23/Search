import AppKit
import Combine
import XCTest
@testable import DevToolsFull

final class ColorSelectionTests: XCTestCase {
    @MainActor
    func testChangingDeclarationsStopsOnlyThePreviousEditInThisSession() async {
        let left = DeveloperElementsState(properties: .init())
        let right = DeveloperElementsState(properties: .init())
        var closed: [String] = []
        var receipts = Set<AnyCancellable>()
        func observe(_ source: AnyPublisher<NSColor, Never>, _ label: String) -> XCTestExpectation {
            let done = expectation(description: label)
            source.sink(receiveCompletion: { _ in
                closed.append(label)
                done.fulfill()
            }, receiveValue: { _ in
                XCTFail("A delayed colour must not reach an edit after it ends")
            })
            .store(in: &receipts)
            return done
        }
        let first = observe(left.colors.begin(at: .black), "first")
        let other = observe(right.colors.begin(at: .black), "other")
        left.colors.receive(.red)
        let second = observe(left.colors.begin(at: .white), "second")
        await fulfillment(of: [first], timeout: 2)
        XCTAssertEqual(closed, ["first"])
        left.reset()
        await fulfillment(of: [second], timeout: 2)
        XCTAssertEqual(closed, ["first", "second"])
        right.colors.end()
        await fulfillment(of: [other], timeout: 2)
        XCTAssertEqual(closed, ["first", "second", "other"])
    }

    @MainActor
    func testOpeningIsSilentAndOnlyTheLastColourOfADragIsSent() async {
        let picker = DeveloperColorPicking()
        let changed = expectation(description: "New colour")
        var values: [NSColor] = []
        let subscription = picker.begin(at: .black).sink {
            values.append($0)
            changed.fulfill()
        }
        picker.receive(.black)
        try? await Task.sleep(for: .milliseconds(220))
        XCTAssertTrue(values.isEmpty)
        picker.receive(.red)
        picker.receive(.blue)
        await fulfillment(of: [changed], timeout: 2)
        XCTAssertEqual(values, [.blue])
        subscription.cancel()
    }
}
