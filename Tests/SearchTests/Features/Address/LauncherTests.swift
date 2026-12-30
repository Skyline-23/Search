import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Search

@MainActor
final class LauncherTests: WindowTestCase {
    private static let keys = ["launcher.on", "launcher.key"]

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        Self.keys.forEach { testWindows.preferences.store.removeObject(forKey: $0) }
    }

    override func tearDown() async throws {
        Self.keys.forEach { existingTestWindows?.preferences.store.removeObject(forKey: $0) }
    }

    func testShortcutPressesAndRegistrationStayInTheirLauncher() {
        let one = TestLauncherShortcut(), other = TestLauncherShortcut()
        let first = isolatedWindows { $0.tools.launcherKey = one }
        let second = isolatedWindows { $0.tools.launcherKey = other }
        for app in [first, second] {
            app.preferences.bench = true
            app.preferences.launcher = true
            app.preferences.launcherKey = .suggested
            app.launcher.start()
        }
        defer {
            first.launcher.dismiss(keeping: false)
            second.launcher.dismiss(keeping: false)
        }
        one.fire()
        XCTAssertTrue(first.launcher.up)
        XCTAssertFalse(second.launcher.up)
        other.fire()
        one.fire()
        XCTAssertFalse(first.launcher.up)
        XCTAssertTrue(second.launcher.up)
        XCTAssertEqual(one.set(code: 49, modifiers: 0), noErr)
        XCTAssertTrue(first.launcher.registered)
        XCTAssertFalse(second.launcher.registered)
        second.launcher.refresh()
        XCTAssertTrue(first.launcher.registered)
        first.launcher.refresh()
        XCTAssertFalse(first.launcher.registered)
    }

    func testActivationDismissesOnlyTheLauncherOnItsOwnDesktop() async {
        let first = isolatedWindows(), other = isolatedWindows()
        for app in [first, other] {
            app.preferences.bench = true
            app.preferences.launcher = true
            app.preferences.launcherKey = .suggested
            app.launcher.start()
            app.launcher.show()
            XCTAssertTrue(app.launcher.up)
        }
        defer {
            first.launcher.dismiss(keeping: false)
            other.launcher.dismiss(keeping: false)
        }
        first.desktop.appEvents.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        // Wait behind the launcher's receive(on: .main) delivery.
        await withCheckedContinuation { marker in
            DispatchQueue.main.async { marker.resume() }
        }
        XCTAssertFalse(first.launcher.up)
        XCTAssertTrue(other.launcher.up)
    }

    func testOffUntilAskedForAndNoKeyTaken() {
        let prefs = reloadedPreferences()
        XCTAssertFalse(prefs.launcher)
        XCTAssertNil(prefs.launcherKey)
    }

    func testChosenKeyIsKeptAndTakenAway() {
        let prefs = reloadedPreferences()
        prefs.launcher = true
        prefs.launcherKey = LauncherKey(combo: KeyCombo("k", option: true), code: 40)
        let again = reloadedPreferences()
        XCTAssertTrue(again.launcher)
        XCTAssertEqual(again.launcherKey, LauncherKey(combo: KeyCombo("k", option: true), code: 40))
        prefs.launcherKey = nil
        XCTAssertNil(reloadedPreferences().launcherKey)
        XCTAssertNil(testWindows.preferences.store.data(forKey: "launcher.key"))
    }

    func testAnUnreadableKeyIsNone() {
        testWindows.preferences.store.set(Data("not a key".utf8), forKey: "launcher.key")
        XCTAssertNil(reloadedPreferences().launcherKey)
    }

    func testOfferedKeyIsShiftCommandSpaceAndOursToGive() {
        XCTAssertEqual(LauncherKey.suggested.combo.display, "⇧⌘Space")
        XCTAssertEqual(LauncherKey.suggested.code, UInt16(kVK_Space))
        XCTAssertTrue(LauncherKey.suggested.combo.isUsable)
        XCTAssertFalse(testWindows.shortcuts.rules.isReserved(LauncherKey.suggested.combo))
        XCTAssertTrue(LauncherKey.allows(LauncherKey.suggested.combo, under: testWindows.shortcuts.rules))
        // Spotlight's own, without ⇧, never is the launcher's (a command
        // inside Search may have it, #1956), nor an extension's.
        XCTAssertFalse(LauncherKey.allows(KeyCombo("space"), under: testWindows.shortcuts.rules))
        XCTAssertTrue(KeyCombo.isBrowserOnly(KeyCombo("space")))
    }

    func testCarbonGetsTheModifiersHeld() {
        XCTAssertEqual(HotKey.modifiers(of: LauncherKey.suggested.combo), UInt32(cmdKey | shiftKey))
        XCTAssertEqual(HotKey.modifiers(of: KeyCombo("k", command: false, option: true, control: true)),
                       UInt32(optionKey | controlKey))
        XCTAssertEqual(HotKey.modifiers(of: KeyCombo("f5", command: false)), 0)
    }

    func testMacOSsOwnKeysAreToldApart() {
        let code = kHISymbolicHotKeyCode as String
        let flags = kHISymbolicHotKeyModifiers as String
        let on = kHISymbolicHotKeyEnabled as String
        // As macOS 26 lists them: ⇧⌘3, Mission Control's ⌃↑ with fn, and
        // ⇧⌘4 switched off in System Settings.
        let entries: [[String: Any]] = [
            [code: kVK_ANSI_3, flags: cmdKey | shiftKey, on: true],
            [code: kVK_UpArrow, flags: controlKey | 0x20000, on: true],
            [code: kVK_ANSI_4, flags: cmdKey | shiftKey, on: false],
        ]
        func used(_ key: Int, _ held: Int) -> Bool {
            HotKey.usedByMacOS(code: UInt16(key), modifiers: UInt32(held), in: entries)
        }
        XCTAssertTrue(used(kVK_ANSI_3, cmdKey | shiftKey))
        XCTAssertTrue(used(kVK_UpArrow, controlKey))
        // Held with one more modifier, it is a key of its own.
        XCTAssertFalse(used(kVK_ANSI_3, cmdKey | shiftKey | optionKey))
        XCTAssertFalse(used(kVK_ANSI_4, cmdKey | shiftKey))
        XCTAssertFalse(used(kVK_Space, cmdKey | shiftKey))
    }

    func testKeyStandsAsideOnlyWithAWindowOfSearchInFront() {
        XCTAssertTrue(Launcher.standsAside(active: true, windowShowing: true))
        // Search in front with every window closed or in the Dock.
        XCTAssertFalse(Launcher.standsAside(active: true, windowShowing: false))
        // Another app in front of Search's windows.
        XCTAssertFalse(Launcher.standsAside(active: false, windowShowing: true))
        XCTAssertFalse(Launcher.standsAside(active: false, windowShowing: false))
    }

    /// With Return opening a small window, which ⌘L can't, the key is the
    /// launcher's with a window of Search's in front too (idea 1446).
    func testKeyStaysTheLaunchersInSearchForASmallWindow() {
        XCTAssertFalse(Launcher.standsAside(active: true, windowShowing: true, little: true))
        XCTAssertFalse(Launcher.standsAside(active: true, windowShowing: false, little: true))
        XCTAssertFalse(Launcher.standsAside(active: false, windowShowing: true, little: true))
        XCTAssertTrue(Launcher.standsAside(active: true, windowShowing: true, little: false))
    }

    /// Also with Search in front (#1970): off unless turned on, and on, the
    /// key is the launcher's with a window of Search's in front as well.
    func testAlsoWithSearchInFrontIsOffUnlessTurnedOn() {
        XCTAssertFalse(reloadedPreferences().launcherInSearch)
        let prefs = testWindows.preferences
        let saved = (prefs.launcher, prefs.launcherKey, prefs.launcherLittle, prefs.launcherInSearch)
        defer { (prefs.launcher, prefs.launcherKey, prefs.launcherLittle, prefs.launcherInSearch) = saved }
        prefs.launcherLittle = false
        prefs.launcherInSearch = true
        XCTAssertTrue(reloadedPreferences().launcherInSearch, "kept")
        XCTAssertFalse(Launcher.standsAside(active: true, windowShowing: true,
                                            little: prefs.launcherLittle || prefs.launcherInSearch))
        XCTAssertTrue(SettingsIndex.find("also with search in front").contains { $0.id == "launcher.inSearch" && $0.within == "launcher.on" })
    }

    /// Escape gives the app the field came up over its place in front back;
    /// opening something, or a click into another app, doesn't; and with
    /// Search itself in front (a small window), nothing is handed (idea 1449).
    func testPutAwayHandsTheFrontBackToTheAppItWasOver() {
        let own: pid_t = 100
        let other: pid_t = 200
        XCTAssertTrue(Launcher.handsBack(.put, previous: other, own: own))
        XCTAssertFalse(Launcher.handsBack(.opened, previous: other, own: own))
        XCTAssertFalse(Launcher.handsBack(.elsewhere, previous: other, own: own))
        XCTAssertFalse(Launcher.handsBack(.searchCame, previous: other, own: own))
        // Raised with Search in front, as Open in a small window allows.
        XCTAssertFalse(Launcher.handsBack(.put, previous: own, own: own))
        XCTAssertFalse(Launcher.handsBack(.put, previous: nil, own: own))
        XCTAssertFalse(Launcher.handsBack(.opened, previous: own, own: own))
    }

    func testReturnTakesTopSuggestionInGlobalField() throws {
        let page = try XCTUnwrap(URL(string: "https://global-field.example/"))
        _ = NSApplication.shared
        let activationPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.prohibited)
        let browser = testWindows.makeWindow(record: WindowRecord())
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        browser.window = window
        let previous = testWindows.focus.browser
        let prefs = browser.prefs
        let saved = (prefs.launcher, prefs.launcherLittle, prefs.bench, prefs.returnTakesTop)
        let launcher = testWindows.launcher
        let query = "kettlebell symposium"
        browser.history.record(page, title: "Kettlebell symposium")
        testWindows.focus.set(browser)
        defer {
            launcher.dismiss(keeping: false)
            (prefs.launcher, prefs.launcherLittle, prefs.bench, prefs.returnTakesTop) = saved
            testWindows.focus.set(previous)
            browser.history.forget(History.identity(for: page))
            browser.closeAll()
            window.close()
            NSApp.setActivationPolicy(activationPolicy)
        }
        prefs.launcher = true
        prefs.launcherLittle = false
        prefs.bench = true
        prefs.returnTakesTop = false
        launcher.show()
        launcher.type(query)
        XCTAssertEqual(launcher.offers.first?.url, page)
        XCTAssertNil(launcher.ending)
        XCTAssertNil(launcher.picked)

        prefs.returnTakesTop = true
        launcher.type(query)
        XCTAssertEqual(launcher.picked, 0)
        XCTAssertEqual(launcher.completed, query)
        launcher.walk(-1)
        XCTAssertNil(launcher.picked)

        launcher.type("https://global-field.example/")
        XCTAssertNil(launcher.picked)

        launcher.type(query)
        launcher.submit()
        XCTAssertEqual(browser.active?.address, page)
    }

    func testAsyncResultsSurviveOnlyWhileTheSameLauncherIsOpen() async throws {
        let page = try XCTUnwrap(URL(string: "https://separate-launcher.example/"))
        _ = NSApplication.shared
        let activationPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.prohibited)
        let browser = testWindows.makeWindow(record: WindowRecord())
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        browser.window = window
        let previous = testWindows.focus.browser
        let prefs = browser.prefs
        let saved = (prefs.launcher, prefs.launcherLittle, prefs.bench, prefs.returnTakesTop)
        let launcher = testWindows.launcher
        let query = "independent launcher"
        browser.history.record(page, title: "Independent launcher")
        testWindows.focus.set(browser)
        defer {
            launcher.dismiss(keeping: false)
            (prefs.launcher, prefs.launcherLittle, prefs.bench, prefs.returnTakesTop) = saved
            testWindows.focus.set(previous)
            browser.history.forget(History.identity(for: page))
            browser.closeAll()
            window.close()
            NSApp.setActivationPolicy(activationPolicy)
        }
        prefs.launcher = true
        prefs.launcherLittle = false
        prefs.bench = true
        prefs.returnTakesTop = false
        launcher.show()
        await launcher.userTyped(query)?.value
        XCTAssertEqual(launcher.offers.first?.url, page)
        let outdated = try XCTUnwrap(launcher.userTyped("old draft"))
        launcher.dismiss(keeping: false)
        await outdated.value
        XCTAssertFalse(launcher.up)
        XCTAssertTrue(launcher.offers.isEmpty)
        XCTAssertEqual(launcher.typed, "")
    }
}
