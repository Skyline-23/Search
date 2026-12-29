import WebKit
import XCTest
@testable import Search

/// Another profile's tabs drawn for a swipe (PeekBeyond.swift) are pictures:
/// they never open that profile's store, with its cookies.
@MainActor
final class PeekBeyondTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testADrawnTabHasAnEmptyStoreOfNoProfile() {
        let one = Tab(services: testWindows.pageServices, drawing: ()), two = Tab(services: testWindows.pageServices, drawing: ())
        XCTAssertFalse(one.store.isPersistent)
        XCTAssertTrue(one.store === two.store)
        XCTAssertFalse(one.store === testWindows.directory.websites.profile(Profile.personalID))
    }

    func testTheFileRowIsMadeOfDrawnTabsOnly() throws {
        _ = NSApplication.shared
        let windows = isolatedWindows()
        let browser = windows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let space = UUID(), profile = UUID()
        let pin = PinDef(id: UUID(), letter: "A", home: "https://pin.example/", title: "Pin")
        windows.pins.adopt([space: [pin]], in: [space], shared: [], profile: profile)
        let pages = [
            Session.Entry(url: pin.home, title: pin.title, pin: pin.letter, pinID: pin.id),
            Session.Entry(url: "https://page.example/", title: "Page")
        ]
        windows.sessions.write(space, Session.Shape(tabs: pages, active: 1), true)
        let stores = Set(browser.directory.websites.all.map(ObjectIdentifier.init))
        let row = browser.drawnRow(space, profile: profile)
        XCTAssertEqual(row.tabs.map(\.title), ["Pin", "Page"])
        XCTAssertEqual(row.tabs.first?.pinID, pin.id)
        XCTAssertEqual(row.active, row.tabs.last?.id)
        for tab in row.tabs {
            XCTAssertTrue(tab.store === browser.pageServices.drawingStore)
            XCTAssertFalse(tab.store.isPersistent)
            XCTAssertNil(tab.built)
            XCTAssertTrue(tab.services === browser.pageServices)
        }
        XCTAssertEqual(Set(browser.directory.websites.all.map(ObjectIdentifier.init)), stores)
    }
}
