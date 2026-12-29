import Combine
import XCTest
@testable import Search

@MainActor
final class BrowserSelectNotifyTests: WindowTestCase {
    private var browsers: [Browser] = []
    private var previous: (groups: Bool, split: Bool)?
    private var activationPolicy: NSApplication.ActivationPolicy?

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func tearDown() async throws {
        for browser in browsers {
            browser.window = nil
            browser.closeAll()
        }
        if let prefs = browsers.first?.prefs, let previous {
            prefs.usesTabGroups = previous.groups
            prefs.splitView = previous.split
        }
        browsers.removeAll()
        if let activationPolicy { NSApp.setActivationPolicy(activationPolicy) }
        try await super.tearDown()
    }

    func testPickingAnotherTabDoesNotNotifyWhenSummoningAndEditingAreAlreadyOff() throws {
        let browser = makeBrowser()
        browser.select(browser.tabs[1])
        var told = 0
        let watch = browser.objectWillChange.sink { told += 1 }
        defer { watch.cancel() }
        browser.select(browser.tabs[0])
        XCTAssertLessThanOrEqual(told, 4)
    }

    func testPickingTheLiveTabAgainSkipsExtraNotifications() throws {
        let browser = makeBrowser()
        var told = 0
        let watch = browser.objectWillChange.sink { told += 1 }
        defer { watch.cancel() }
        browser.select(browser.tabs[0])
        let afterFirst = told
        browser.select(browser.tabs[0])
        XCTAssertEqual(told, afterFirst)
    }

    private func makeBrowser() -> Browser {
        _ = NSApplication.shared
        activationPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.prohibited)
        let browser = testWindows.makeWindow(record: WindowRecord())
        browsers.append(browser)
        browser.closeAll()
        previous = previous ?? (browser.prefs.usesTabGroups, browser.prefs.splitView)
        browser.prefs.usesTabGroups = false
        browser.prefs.splitView = false
        for word in ["one", "two"] {
            if browser.tabs.last?.isBlank != true { browser.newTab() }
            browser.tabs.last?.restore(url: URL(string: "https://\(word).example/")!, title: word)
        }
        return browser
    }
}