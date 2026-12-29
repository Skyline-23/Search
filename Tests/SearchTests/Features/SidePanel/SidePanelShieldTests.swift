import AppKit
import WebKit
import XCTest
@testable import Search

/// A website in the side panel is under the blocker as a tab's page is
/// (#2660): its page's controller is registered with Shield and tuned for
/// the site it opens on. Before, the panel's page was made apart from the
/// tabs' and never given the blocker's lists, nor your own filters.
@MainActor
final class SidePanelShieldTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
    }

    func testTheSidePanelsPageIsTunedForItsSite() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer {
            browser.pageServices.panels.drop(in: browser)
            browser.closeAll()
        }
        browser.pageServices.panels.loadSite(URL(string: "https://www.example.com/panel")!, space: browser.spaceID, in: browser)
        let web = try XCTUnwrap(browser.pageServices.panels.web(in: browser))

        let tuned = testWindows.pageServices.loading.shield.tuned(web.configuration.userContentController)
        XCTAssertTrue(tuned.watched, "the blocker has the panel's page")
        XCTAssertEqual(tuned.host, browser.curtain.host(of: URL(string: "https://www.example.com/panel")),
                       "tuned for the site it opens on, as a tab's page is")
    }

    func testATabsPageIsTunedTheSameWay() throws {
        // The rule the panel now follows: a tab's page, made, is the blocker's.
        let tab = Tab(services: testWindows.pageServices)
        tab.restore(url: URL(string: "https://example.com/")!, title: "Example")
        let controller = tab.web.configuration.userContentController
        XCTAssertTrue(testWindows.pageServices.loading.shield.tuned(tab.contentController ?? controller).watched)
    }
}
