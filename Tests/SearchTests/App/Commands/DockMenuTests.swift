import AppKit
import XCTest
@testable import Search

/// The Dock icon's menu: New Window and New Private Tab (idea 1490).
@MainActor
final class DockMenuTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testDelegateUsesOnlyTheAssignedRegistry() {
        let first = isolatedWindows()
        let other = isolatedWindows()
        let a = Links(windows: first)
        let b = Links(windows: other)
        XCTAssertTrue(a.windows === first)
        XCTAssertTrue(b.windows === other)
        XCTAssertTrue(a.windows.all.isEmpty)
        XCTAssertTrue(b.windows.all.isEmpty)
        _ = a.windows.scene
        XCTAssertEqual(first.all.count, 1)
        XCTAssertTrue(other.all.isEmpty)
    }

    func testDockMenuOffersNewWindowAndPrivateTab() throws {
        let links = Links(windows: isolatedWindows())
        let menu = try XCTUnwrap(links.applicationDockMenu(NSApplication.shared))
        XCTAssertEqual(menu.items.map(\.title), ["New Window", "New Private Tab"])
        XCTAssertTrue(menu.items.allSatisfy { $0.target === links && $0.action != nil })
    }
}
