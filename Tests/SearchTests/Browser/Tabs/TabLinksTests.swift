import AppKit
import WebKit
import XCTest
@testable import Search

/// #2107: Tab skipped the links on a page that Safari reached, with Safari's
/// "Press Tab to highlight each item on a webpage" on. Settings › Keyboard &
/// Mouse › Tab highlights each item on a page is that switch: off by
/// default as in Safari, given to every new page, and to the pages already
/// open the moment it turns. No window is shown.
@MainActor
final class TabLinksTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testOffByDefaultAsInSafari() {
        testWindows.preferences.store.removeObject(forKey: Preferences.tabLinksKey)
        XCTAssertFalse(reloadedPreferences().tabHighlightsLinks)
        XCTAssertFalse(testWindows.pageServices.configuration().preferences.tabFocusesLinks, "a new page: Tab goes to fields and buttons")
    }

    func testTheSwitchReachesNewAndOpenPages() {
        let prefs = testWindows.preferences
        prefs.tabHighlightsLinks = false
        let open = PageView(surface: testWindows.pageServices.surface, frame: .zero, configuration: testWindows.pageServices.configuration())
        let other = isolatedWindows().pageServices
        let second = PageView(surface: other.surface, frame: .zero, configuration: other.configuration())
        XCTAssertFalse(open.configuration.preferences.tabFocusesLinks)

        prefs.tabHighlightsLinks = true
        XCTAssertFalse(second.configuration.preferences.tabFocusesLinks)
        XCTAssertTrue(open.configuration.preferences.tabFocusesLinks, "a page already open follows the switch")
        XCTAssertTrue(testWindows.pageServices.configuration().preferences.tabFocusesLinks, "and a new one starts with it")

        prefs.tabHighlightsLinks = false
        XCTAssertFalse(open.configuration.preferences.tabFocusesLinks)
    }

    func testFoundInSettings() {
        for words in ["tab key", "keyboard navigation", "highlight each item"] {
            XCTAssertTrue(SettingsIndex.find(words).contains { $0.id == "keys.tabLinks" }, words)
        }
    }
}
