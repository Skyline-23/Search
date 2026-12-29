import AppKit
import XCTest
@testable import Search

@MainActor
final class FloatingAddressCommandTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testCommandLCanFloatWithTheBarVisibleInEachLayout() throws {
        _ = NSApplication.shared
        let prefs = testWindows.preferences
        let before = (prefs.sidebar, prefs.sideIcons, prefs.addressPlace, prefs.addressLine, prefs.floatingAddressOnCommand)
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer {
            browser.closeAll()
            (prefs.sidebar, prefs.sideIcons, prefs.addressPlace, prefs.addressLine, prefs.floatingAddressOnCommand) = before
        }

        browser.welcoming = false
        browser.newsShowing = false
        browser.folded = false
        prefs.addressLine = true
        prefs.sideIcons = false
        let url = try XCTUnwrap(URL(string: "https://example.com/address?q=search"))
        try XCTUnwrap(browser.active).restore(url: url, title: "Example")

        let layouts: [(sidebar: Bool, place: AddressPlace)] = [(false, .side), (true, .side), (true, .page)]
        for (sidebar, place) in layouts {
            prefs.sidebar = sidebar
            prefs.addressPlace = place
            XCTAssertTrue(browser.addressLineInSight)

            prefs.floatingAddressOnCommand = false
            browser.edit()
            XCTAssertTrue(browser.editingInline)
            browser.dismiss()

            prefs.floatingAddressOnCommand = true
            browser.edit()
            XCTAssertTrue(browser.editing)
            XCTAssertFalse(browser.editingInline)
            XCTAssertTrue(browser.addressLineInSight)
            XCTAssertEqual(browser.typed, url.absoluteString)
            browser.dismiss()

            browser.edit(inAddressLine: true)
            XCTAssertTrue(browser.editingInline)
            XCTAssertEqual(browser.typed, url.absoluteString)
            browser.dismiss()

            // With A click on the address bar opens the floating
            // field: over the page, the whole address in it, as Arc's.
            browser.edit(inAddressLine: false, floating: true)
            XCTAssertTrue(browser.editing)
            XCTAssertFalse(browser.editingInline)
            XCTAssertEqual(browser.typed, url.absoluteString)
            browser.dismiss()
        }
    }

    func testTheOptionIsOffByDefaultAndBelongsToTheAddressBarSetting() throws {
        let key = "address.floatingOnCommand"
        let saved = testWindows.preferences.store.object(forKey: key)
        let savedBar = testWindows.preferences.store.object(forKey: "address.shown")
        defer {
            testWindows.preferences.store.set(saved, forKey: key)
            testWindows.preferences.store.set(savedBar, forKey: "address.shown")
        }
        testWindows.preferences.store.removeObject(forKey: key)
        let prefs = reloadedPreferences()
        XCTAssertFalse(prefs.floatingAddressOnCommand)

        let item = try XCTUnwrap(SettingsIndex.item(key))
        XCTAssertEqual(item.within, "address.shown")
        XCTAssertTrue(SettingsIndex.find("floating address").contains { $0.id == key })
        prefs.addressLine = false
        XCTAssertFalse(SettingsIndex.applies(item, prefs))
        prefs.addressLine = true
        XCTAssertTrue(SettingsIndex.applies(item, prefs))

        prefs.floatingAddressOnCommand = true
        XCTAssertTrue(reloadedPreferences().floatingAddressOnCommand)
        prefs.floatingAddressOnCommand = false
        XCTAssertFalse(reloadedPreferences().floatingAddressOnCommand)
    }
}
