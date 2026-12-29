import Combine
import XCTest
@testable import DevToolsFull

final class PanelKeyTests: XCTestCase {
    @MainActor
    func testOnlyTheCurrentPanelCanConsumeAnEventBeforeItReturnsToAppKit() {
        let left = DeveloperPanelKeys()
        let right = DeveloperPanelKeys()
        var seen: [DeveloperPanelKeys.Network] = []
        let receipt = left.network.events.sink { request in
            seen.append(request.command)
            request.handled = request.command != .detailsOpen
        }
        XCTAssertFalse(right.network.send(.find))
        XCTAssertTrue(left.network.send(.find))
        XCTAssertFalse(left.performance.send(.find))
        XCTAssertFalse(left.network.send(.detailsOpen))
        XCTAssertTrue(left.network.send(.closeDetails))
        receipt.cancel()
        XCTAssertFalse(left.network.send(.find))
        XCTAssertEqual(seen, [.find, .detailsOpen, .closeDetails])
    }
}
