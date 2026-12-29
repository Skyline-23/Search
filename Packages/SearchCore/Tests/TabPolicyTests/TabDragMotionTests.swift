import Foundation
import TabPolicy
import XCTest

final class TabDragMotionTests: XCTestCase {
    func testAStationaryHandUsesTheLastClipStepEvenIfTheRowIsAFrameBehind() {
        let start = CGSize(width: 0, height: 8)
        var drag = TabDragMotion(vertical: true, handY: 326, translation: start)
        XCTAssertEqual(drag.translation(start, handY: 326), start)
        drag.scroll(by: 582)
        drag.scroll(by: 36)
        let stale = CGSize(width: 3, height: 874)
        let current = CGSize(width: 3, height: 910)
        XCTAssertEqual(drag.translation(stale, handY: 42), current)
        XCTAssertEqual(drag.translation(current, handY: 42), current)
        XCTAssertEqual(drag.translation(current, handY: 52).height, 900)
    }

    func testReversingDirectionToZeroAndScrollingUp() {
        var drag = TabDragMotion(vertical: true, handY: 42, translation: .zero)
        drag.scroll(by: 45.5)
        drag.scroll(by: -45.5)
        XCTAssertEqual(drag.translation(CGSize(width: 0, height: 45.5), handY: 42), .zero)
        drag.scroll(by: -30)
        XCTAssertEqual(drag.translation(.zero, handY: 52).height, -40)
    }

    func testTopRowAddsItsShiftOnlyWhenComputingTheSlot() {
        let move = CGSize(width: 19, height: -3)
        var drag = TabDragMotion(vertical: false, handY: 50, translation: move)
        drag.scroll(by: 240)
        XCTAssertEqual(drag.shift, 240)
        XCTAssertEqual(drag.translation(move, handY: 70), move)
    }
}
