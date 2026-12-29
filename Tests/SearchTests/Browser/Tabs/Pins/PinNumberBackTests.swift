import AppKit
import XCTest
@testable import Search

/// A pin's ⌘ number pressed again on that pin goes back to the tab before
/// it, with the switch on; with it off, nothing moves (idea 216).
@MainActor
final class PinNumberBackTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// Always on since the Settings rework, an old "off" on disk included:
    /// it only gives a key that did nothing something to do.
    func testAlwaysOn() {
        let saved = testWindows.preferences.store.object(forKey: "pins.numberBack")
        defer { testWindows.preferences.store.set(saved, forKey: "pins.numberBack") }
        testWindows.preferences.store.removeObject(forKey: "pins.numberBack")
        XCTAssertTrue(reloadedPreferences().pinNumberGoesBack)
        testWindows.preferences.store.set(false, forKey: "pins.numberBack")
        XCTAssertTrue(reloadedPreferences().pinNumberGoesBack)
    }

    func testSecondPressGoesBackOnlyWhenOn() {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        let prefs = browser.prefs
        let saved = (prefs.pinNumberGoesBack, prefs.usesTabGroups)
        defer {
            browser.closeAll()
            prefs.pinNumberGoesBack = saved.0
            prefs.usesTabGroups = saved.1
        }
        prefs.usesTabGroups = false
        for number in 1...4 {
            if number > 1 { browser.newTab() }
            browser.tabs.last?.restore(url: URL(string: "about:blank#\(number)")!, title: "Tab \(number)")
        }
        let pin = browser.tabs[0]
        browser.pin(pin)
        defer { browser.unpin(pin) }
        let reading = browser.tabs.first { $0.pin == nil && $0.title == "Tab 3" }!
        XCTAssertEqual(browser.tabShortcutTargets.first?.tab.id, pin.id, "The pin is ⌘1")

        prefs.pinNumberGoesBack = false
        browser.select(reading)
        browser.select(index: 0)
        XCTAssertEqual(browser.activeID, pin.id)
        browser.select(index: 0)
        XCTAssertEqual(browser.activeID, pin.id, "Off: a second press stays on the pin")

        prefs.pinNumberGoesBack = true
        browser.select(reading)
        browser.select(index: 0)
        XCTAssertEqual(browser.activeID, pin.id, "The first press still goes to the pin")
        browser.select(index: 0)
        XCTAssertEqual(browser.activeID, reading.id, "The second goes back to where you were")
        browser.select(index: 0)
        XCTAssertEqual(browser.activeID, pin.id, "And again to the pin")

        // A tab's number, not a pin's, never goes back.
        let other = browser.tabShortcutTargets[1].tab
        browser.select(index: 1)
        XCTAssertEqual(browser.activeID, other.id)
        browser.select(index: 1)
        XCTAssertEqual(browser.activeID, other.id)
    }

    /// Settings › Tabs › Advanced › ⌘1–9 always stay on the tab (#2604):
    /// off unless turned on, and on, a pin's number pressed twice stays.
    func testNumberStaysWhenTurnedOn() {
        _ = NSApplication.shared
        let saved = testWindows.preferences.store.object(forKey: "tabs.numberStays")
        defer { testWindows.preferences.store.set(saved, forKey: "tabs.numberStays") }
        testWindows.preferences.store.removeObject(forKey: "tabs.numberStays")
        XCTAssertFalse(reloadedPreferences().tabNumberStays, "Off unless turned on")
        let browser = testWindows.makeWindow(record: WindowRecord())
        let prefs = browser.prefs
        let groups = prefs.usesTabGroups
        defer {
            browser.closeAll()
            prefs.tabNumberStays = false
            prefs.usesTabGroups = groups
        }
        prefs.usesTabGroups = false
        for number in 1...3 {
            if number > 1 { browser.newTab() }
            browser.tabs.last?.restore(url: URL(string: "about:blank#\(number)")!, title: "Tab \(number)")
        }
        let pin = browser.tabs[0]
        browser.pin(pin)
        defer { browser.unpin(pin) }
        let reading = browser.tabs.first { $0.pin == nil && $0.title == "Tab 3" }!
        XCTAssertTrue(SettingsIndex.apply("tabs.numberStays", true, to: prefs))
        XCTAssertTrue(reloadedPreferences().tabNumberStays, "Kept")
        XCTAssertTrue(SettingsIndex.find("cmd 1 toggle").contains { $0.id == "tabs.numberStays" })
        browser.select(reading)
        browser.select(index: 0)
        XCTAssertEqual(browser.activeID, pin.id)
        browser.select(index: 0)
        XCTAssertEqual(browser.activeID, pin.id, "On: the second press stays on the pin")
        prefs.tabNumberStays = false
        browser.select(index: 0)
        XCTAssertEqual(browser.activeID, reading.id, "Off again: it goes back")
    }
}
