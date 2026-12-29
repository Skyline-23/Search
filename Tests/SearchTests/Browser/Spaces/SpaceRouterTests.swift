import AppKit
import XCTest
@testable import Search

@MainActor
final class SpaceRouterTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testRuleEditsAndOutsideFallbackBelongToTheRequestingApplication() throws {
        _ = NSApplication.shared
        let left = isolatedWindows()
        let right = isolatedWindows()
        let first = left.application.preferences, second = right.application.preferences
        let url = try XCTUnwrap(URL(string: "https://docs.example.org/report"))
        for prefs in [first, second] {
            prefs.usesSpaces = true
            prefs.sendsLinksToSpaces = true
        }
        let id = Space.firstID
        first.setSpaceRoute("example.org", to: id)
        XCTAssertEqual(left.routes.pageLink(url)?.id, id)
        XCTAssertEqual(left.routes.outsideLink(url)?.id, id)
        XCTAssertNil(right.routes.pageLink(url))
        XCTAssertNil(right.routes.outsideLink(url))
        first.setSpaceRoute("example.org", to: UUID())
        XCTAssertEqual(first.spaceRoutes.count, 1)
        XCTAssertNil(left.routes.pageLink(url))
        first.removeSpaceRoute("example.org")
        first.spaceForOtherLinks = id
        XCTAssertEqual(left.routes.outsideLink(url)?.id, id)
        XCTAssertNil(left.routes.pageLink(url))
        first.usesSpaces = false
        XCTAssertNil(left.routes.outsideLink(url))
        XCTAssertTrue(second.spaceRoutes.isEmpty)
    }
}
