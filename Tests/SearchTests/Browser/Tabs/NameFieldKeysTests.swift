import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class NameFieldKeysTests: XCTestCase {
    func testAnotherNameFieldCannotMoveTheOpeningClickCutoff() {
        let first = NameFieldKeys(), second = NameFieldKeys()
        var one: [NameFieldKeys.Action] = [], two: [NameFieldKeys.Action] = []
        let a = first.actions.sink { one.append($0) }
        let b = second.actions.sink { two.append($0) }
        defer { a.cancel(); b.cancel() }

        first.begin(at: 1)
        second.begin(at: 3)
        first.lost(type: .leftMouseDown, at: 2)
        second.lost(type: .leftMouseDown, at: 2)
        drain()
        XCTAssertEqual(one, [.take, .finish])
        XCTAssertEqual(two, [.take, .restore])

        first.cancel()
        second.lost(type: .keyDown, at: 4)
        drain()
        XCTAssertEqual(two.last, .finish)
    }

    func testDisappearingOrReopeningCancelsThePreviousRequestAndRecovery() {
        let field = NameFieldKeys()
        var actions: [NameFieldKeys.Action] = []
        let token = field.actions.sink { actions.append($0) }
        defer { token.cancel() }

        field.begin(at: 1)
        field.lost(type: .rightMouseDown, at: 2)
        field.cancel()
        field.lost(type: .keyDown, at: 3)
        drain()
        XCTAssertEqual(actions, [])

        field.begin(at: 4)
        field.lost(type: .keyDown, at: 5)
        field.begin(at: 6)
        field.lost(type: .mouseMoved, at: 7)
        drain()
        XCTAssertEqual(actions, [.take, .restore])
    }

    private func drain() {
        let ready = expectation(description: "main queue delivered the responder change")
        DispatchQueue.main.async { ready.fulfill() }
        wait(for: [ready], timeout: 2)
    }
}
