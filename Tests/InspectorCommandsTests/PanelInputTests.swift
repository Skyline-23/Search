import Combine
import InspectorCommands
import XCTest

final class PanelInputTests: XCTestCase {
    @MainActor
    func testOnlyTheSubscriberForThisInspectionCanConsumeAnEvent() {
        let left = DeveloperPanelInput<Int>()
        let right = DeveloperPanelInput<Int>()
        var observed: [Int] = []
        let active = left.events.sink { request in
            observed.append(request.command)
            request.handled = request.command == 1
        }
        XCTAssertTrue(left.send(1))
        XCTAssertFalse(right.send(1))
        XCTAssertFalse(left.send(2))
        active.cancel()
        XCTAssertFalse(left.send(1))
        XCTAssertEqual(observed, [1, 2])
    }

    @MainActor
    func testNestedDeliveryDoesNotAcknowledgeTheOuterEvent() {
        let input = DeveloperPanelInput<Int>()
        let active = input.events.sink { request in
            if request.command == 1 {
                XCTAssertTrue(input.send(2))
            } else {
                request.handled = true
            }
        }
        defer { active.cancel() }
        XCTAssertFalse(input.send(1))
    }
}
