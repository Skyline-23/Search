import Combine
import SwiftUI
import XCTest
@testable import DevToolsFull

final class PanelKeyTests: XCTestCase {
    @MainActor
    func testStaleDismissalsCannotCloseAReplacementSheet() throws {
        let sheets = DeveloperSheets()
        let owner = UUID()
        var closed: [UUID] = []
        let token = sheets.dismissals.sink { closed.append($0) }
        defer { token.cancel() }

        sheets.present(id: owner, content: AnyView(EmptyView()))
        let old = DeveloperDismissAction(sheets: sheets, id: try XCTUnwrap(sheets.front?.presentation))
        sheets.present(id: owner, content: AnyView(EmptyView()))
        old()
        XCTAssertTrue(closed.isEmpty)
        sheets.closeFront()
        XCTAssertEqual(closed, [owner])
        sheets.withdraw(owner)
        sheets.closeFront()
        XCTAssertEqual(closed, [owner])
    }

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
