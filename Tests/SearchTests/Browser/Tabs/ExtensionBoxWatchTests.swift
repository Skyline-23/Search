import AppKit
import WebKit
import XCTest
@testable import Search

@MainActor
final class ExtensionBoxWatchTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testAQueuedRetryDoesNotRemoveAnotherTabsWatch() async throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("New tab extensions require macOS 15.4") }
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = browser.newTab()
        let view = tab.web
        let site = try XCTUnwrap(URL(string: "https://new.example/"))
        view.loadSimulatedRequest(URLRequest(url: site), responseHTML: "<title>New</title>")
        let limit = Date().addingTimeInterval(5)
        while (tab.committed != site || view.isLoading) && Date() < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(tab.committed, site)
        browser.activeID = tab.id
        browser.editing = true
        browser.typed = ""
        browser.ownBoxWatch = .init(tab: tab.id, extensionID: "loading", trusted: false)
        browser.watchOwnBox(tab)
        _ = try await view.evaluateJavaScript("document.readyState", in: nil, contentWorld: Web.world)
        XCTAssertEqual(browser.ownBoxWatch?.extensionID, "loading")
        let next = UUID()
        browser.ownBoxWatch = .init(tab: next, extensionID: "next", trusted: false)
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertEqual(browser.ownBoxWatch?.tab, next)
        XCTAssertTrue(browser.editing)
    }
}
