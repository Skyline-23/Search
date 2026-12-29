import AppKit
import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class SitePanelFrameRateTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testWebsitePanelFollowsFrameRateAtCreationAndWhileOpen() throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        let pages = browser.pageServices.panels
        let original = browser.prefs.fastPages
        defer {
            pages.drop(in: browser)
            browser.prefs.fastPages = original
        }

        browser.prefs.fastPages = .always
        pages.loadSite(try XCTUnwrap(URL(string: "about:blank")), space: browser.spaceID, in: browser)
        let web = try XCTUnwrap(pages.web(in: browser))
        let preferences = web.configuration.preferences
        guard FrameRate.prefersNear60(preferences) != nil else {
            throw XCTSkip("WebKit has no frame rate preference")
        }
        XCTAssertEqual(FrameRate.prefersNear60(preferences), false)
        browser.prefs.fastPages = .never
        XCTAssertEqual(FrameRate.prefersNear60(preferences), true)
        browser.prefs.fastPages = .always
        XCTAssertEqual(FrameRate.prefersNear60(preferences), false)

        pages.drop(in: browser)
        XCTAssertFalse(pages.siteViews.contains { $0 === web })
    }

    func testASubscriptionDoesNotKeepTheSystemPowerMonitorAlive() {
        weak var released: SystemPagePower?
        var changes: [Bool] = []
        var subscriptions = Set<AnyCancellable>()
        do {
            let monitor = SystemPagePower()
            released = monitor
            monitor.connected.sink { changes.append($0) }.store(in: &subscriptions)
            monitor.connected.sink { changes.append($0) }.store(in: &subscriptions)
            XCTAssertEqual(changes.count, 2)
        }
        XCTAssertNil(released)
        subscriptions.removeAll()
    }

    func testChangingModesStopsListeningToTheOtherSource() {
        let power = TestPagePower()
        let other = isolatedWindows { $0.pages.display.power = power }
        let first = testWindows.pageServices.frameRate
        let second = other.pageServices.frameRate
        testWindows.preferences.fastPages = .never
        other.preferences.fastPages = .onPower
        XCTAssertFalse(first.fast)
        XCTAssertTrue(second.fast)
        power.source.send(false)
        XCTAssertFalse(second.fast)
        other.preferences.fastPages = .always
        XCTAssertTrue(second.fast)
        power.source.send(true)
        power.source.send(false)
        XCTAssertTrue(second.fast)
        XCTAssertFalse(first.fast)
        other.preferences.fastPages = .never
        power.source.send(true)
        XCTAssertFalse(second.fast)
    }
}
