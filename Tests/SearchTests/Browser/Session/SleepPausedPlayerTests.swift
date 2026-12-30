import AppKit
import WebKit
import XCTest
@testable import Search

/// A tab whose page played sound and was paused waits at least Later's two
/// hours from when it was last heard before it sleeps, so a SoundCloud track
/// is still where it was (#1906). Memory pressure doesn't wait for it.
@MainActor
final class SleepPausedPlayerTests: WindowTestCase {
    private var browser: Browser!

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        browser = testWindows.makeWindow(record: WindowRecord())
    }

    override func tearDown() async throws {
        browser.closeAll()
        browser = nil
        try await super.tearDown()
    }

    private func tab(heard: Date?) -> Tab {
        let tab = Tab(services: testWindows.pageServices, configuration: WKWebViewConfiguration())
        tab.touch(at: Date().addingTimeInterval(-40 * 60))
        tab.lastHeard = heard
        return tab
    }

    func testQuietPageSleepsAfterTheWait() {
        XCTAssertTrue(browser.leftLongEnough(tab(heard: nil), SleepPace.normal.wait))
    }

    func testPausedPlayerWaitsLonger() {
        let paused = tab(heard: Date().addingTimeInterval(-35 * 60))
        XCTAssertFalse(browser.leftLongEnough(paused, SleepPace.normal.wait))
        XCTAssertFalse(browser.leftLongEnough(paused, SleepPace.sooner.wait))
    }

    func testPausedPlayerSleepsAfterLater() {
        let paused = tab(heard: Date().addingTimeInterval(-SleepPace.later.wait - 60))
        XCTAssertTrue(browser.leftLongEnough(paused, SleepPace.normal.wait))
    }

    func testMemoryPressureDoesNotWait() {
        let paused = tab(heard: Date().addingTimeInterval(-60))
        XCTAssertTrue(browser.leftLongEnough(paused, 5 * 60, pressed: true))
    }

    func testStillNeedsTheLook() {
        let paused = tab(heard: Date().addingTimeInterval(-3 * 60 * 60))
        paused.touch(at: Date())
        XCTAssertFalse(browser.leftLongEnough(paused, SleepPace.normal.wait))
    }
}
