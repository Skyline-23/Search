import XCTest
@testable import Search

/// The commands on a real window: going to tabs, then walking back and on.
@MainActor
final class TabJumpsBrowserTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testPreviousVisitedTabWalksBackOneTabEachPress() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        for number in 1...4 {
            if number > 1 { browser.newTab() }
            browser.tabs.last?.restore(url: try XCTUnwrap(URL(string: "https://example.com/\(number)")), title: "Tab \(number)")
        }
        let tabs = browser.tabs
        for tab in [tabs[0], tabs[2], tabs[1], tabs[3]] { browser.select(tab) }

        browser.jumpTab(back: true)
        XCTAssertEqual(browser.activeID, tabs[1].id)
        browser.jumpTab(back: true)
        XCTAssertEqual(browser.activeID, tabs[2].id, "a second press goes further, not back again")
        browser.jumpTab(back: false)
        XCTAssertEqual(browser.activeID, tabs[1].id)

        // Closed while walked past: skipped on the way back.
        browser.close(tabs[2])
        browser.select(tabs[1])
        browser.jumpTab(back: true)
        XCTAssertEqual(browser.activeID, tabs[0].id)
    }
}
