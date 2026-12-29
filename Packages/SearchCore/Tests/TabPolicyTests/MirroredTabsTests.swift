import TabPolicy
import XCTest

final class MirroredTabsTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    // MARK: - plan

    func testATwinNewToTheWindowIsMadeInItsPlace() {
        let plan = MirroredTabs.plan([a, c], twins: [a, b, c], known: [a, b, c])
        XCTAssertEqual(plan.order, [.kept(0), .made(1), .kept(1)])
        XCTAssertEqual(plan.gone, [])
    }

    func testATwinClosedElsewhereGoes() {
        let plan = MirroredTabs.plan([a, b, c], twins: [a, c], known: [a, b, c])
        XCTAssertEqual(plan.order, [.kept(0), .kept(2)])
        XCTAssertEqual(plan.gone, [1])
    }

    func testTheTwinsOrderWins() {
        let plan = MirroredTabs.plan([a, b, c], twins: [c, a, b], known: [a, b, c])
        XCTAssertEqual(plan.order, [.kept(2), .kept(0), .kept(1)])
    }

    func testTheWindowsOwnTabsStayAfterTheTabTheyFollowed() {
        // nil: an empty or private tab; d: a tab no window has said yet.
        let plan = MirroredTabs.plan([nil, a, d, b, nil], twins: [b, a], known: [a, b])
        XCTAssertEqual(plan.order, [.kept(0), .kept(3), .kept(4), .kept(1), .kept(2)])
        XCTAssertEqual(plan.gone, [])
    }

    func testATabNeverSaidIsNotTakenForClosed() {
        // Turned on with each window's tabs of its own: they come together.
        let plan = MirroredTabs.plan([c, d], twins: [a, b], known: [a, b])
        XCTAssertEqual(plan.order, [.kept(0), .kept(1), .made(0), .made(1)])
        XCTAssertEqual(plan.gone, [])
    }

    func testOneTabForEachTwin() {
        let plan = MirroredTabs.plan([a, a], twins: [a], known: [a])
        XCTAssertEqual(plan.order, [.kept(0)])
        XCTAssertEqual(plan.gone, [1])
    }
}
