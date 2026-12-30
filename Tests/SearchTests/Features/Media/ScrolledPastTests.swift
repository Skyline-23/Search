import WebKit
import XCTest
@testable import Search

/// Float the video on its own › I scroll down the page (ScrolledPast.swift):
/// off unless turned on, apart from the choice above it, and picture in
/// picture let in for it. What the page says: Tests/float_scrolled.py.
@MainActor
final class ScrolledPastTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testOffUnlessTurnedOnAndApartFromTheOtherChoices() {
        let prefs = isolatedPreferences()
        XCTAssertFalse(prefs.floatsScrolled)
        prefs.floatOwn = .tabsOrApps
        XCTAssertFalse(prefs.floatsScrolled || prefs.allowsSystemPiP, "Tabs or apps is as it was")

        prefs.floatOwn = .never
        prefs.floatsScrolled = true
        XCTAssertTrue(prefs.allowsSystemPiP, "with Search's window chosen too")
        XCTAssertEqual(prefs.floatOwn, .never)
        prefs.floatOwn = .tabs
        XCTAssertTrue(isolatedPreferences(store: prefs.store).floatsScrolled)
        prefs.floatsScrolled = false
        XCTAssertFalse(prefs.allowsSystemPiP)
    }

    func testOnlyPagesBelongingToTheAppWithTheSwitchArmTheScrollWatcher() {
        _ = NSApplication.shared
        let left = isolatedWindows()
        let right = isolatedWindows()
        left.preferences.floatsScrolled = true
        let first = Tab(services: left.pageServices)
        let second = Tab(services: right.pageServices)
        func watching(_ tab: Tab) -> Bool {
            tab.web.configuration.userContentController.userScripts.contains { $0.source == ScrolledPast.watch }
        }
        XCTAssertTrue(watching(first))
        XCTAssertFalse(watching(second))
        left.preferences.floatsScrolled = false
        right.preferences.floatStyle = .system
        XCTAssertFalse(left.preferences.allowsSystemPiP)
        XCTAssertTrue(right.preferences.allowsSystemPiP)
        first.arm(hiding: "")
        second.arm(hiding: "")
        XCTAssertFalse(watching(first))
        XCTAssertFalse(watching(second))
    }

    func testHiddenScrollEventsStayInTheirPlaybackSession() {
        _ = NSApplication.shared
        let windows = isolatedWindows()
        let first = windows.makeWindow(record: WindowRecord())
        let other = windows.makeWindow(record: WindowRecord())
        defer { first.closeAll(); other.closeAll() }
        let page = Tab(services: windows.pageServices)
        first.scrolled(page, past: true)
        first.scrolled(page, past: false)
        XCTAssertEqual(first.playback.scrollObservations, [true, false])
        XCTAssertTrue(other.playback.scrollObservations.isEmpty)
    }

    func testALineUnderFloatTheVideoOnItsOwn() {
        XCTAssertEqual(SettingsIndex.item(ScrolledPast.key)?.within, "float.own")
        XCTAssertTrue(SettingsIndex.find("scroll").contains { $0.id == ScrolledPast.key })
    }

    func testOnlyAVideoScrolledPastFliesFromThePagesEdge() {
        XCTAssertTrue(NativePiP.script(toggle: false, scrolled: true).contains("__officeFlying"))
        XCTAssertFalse(NativePiP.script(toggle: false).contains("__officeFlying"))
        XCTAssertFalse(NativePiP.script(toggle: true).contains("__officeFlying"))
    }
}
