import AppKit
import Combine
import XCTest
@testable import Search

/// A menu opened from the folded column — a tab's right-click menu, the
/// column's own — opens beside the column, and going to it leaves the
/// column. The pointer leaving used to fold the column away while the menu
/// was still open, and a Site Information… card was left hanging from a
/// column that had gone (see Fold.holding).
@MainActor
final class OpenMenusTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testMenusOpenAndCloseInTurn() {
        _ = NSApplication.shared
        let menus = OpenMenus(tracking: WindowInput.application.menuTracking)
        XCTAssertFalse(menus.isOpen)
        let menu = NSMenu()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        XCTAssertTrue(menus.isOpen)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        XCTAssertFalse(menus.isOpen)
    }

    /// A submenu is a menu of its own: the column stays out while it is up,
    /// and still after it ends, while its menu is.
    func testASubmenuHoldsTheColumnUntilItAndItsMenuAreDone() {
        _ = NSApplication.shared
        let menus = OpenMenus(tracking: WindowInput.application.menuTracking)
        let menu = NSMenu()
        let submenu = NSMenu()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: submenu)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: submenu)
        XCTAssertTrue(menus.isOpen, "its menu is still open")
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        XCTAssertFalse(menus.isOpen, "nothing is open: the pointer decides again")
    }

    func testDeactivationAndLateEndsStayWithTheApplicationThatReceivedThem() {
        let first = PassthroughSubject<WindowInput.MenuTracking, Never>()
        let second = PassthroughSubject<WindowInput.MenuTracking, Never>()
        let a = OpenMenus(tracking: first.eraseToAnyPublisher())
        let b = OpenMenus(tracking: second.eraseToAnyPublisher())
        first.send(.begin)
        first.send(.begin)
        XCTAssertTrue(a.isOpen)
        XCTAssertFalse(b.isOpen)
        second.send(.begin)
        first.send(.reset)
        first.send(.end)
        XCTAssertFalse(a.isOpen)
        XCTAssertTrue(b.isOpen)
        first.send(.begin)
        XCTAssertTrue(a.isOpen)
    }

    func testApplicationDoesNotKeepTheColumnObserverAlive() {
        weak var observer: OpenMenus?
        autoreleasepool {
            let menus = OpenMenus(tracking: WindowInput.application.menuTracking)
            observer = menus
            XCTAssertNotNil(observer)
        }
        XCTAssertNil(observer)
    }
}
