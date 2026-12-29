import Combine
import XCTest
@testable import Search

/// Settings › Appearance › Darken pages that stay light: hidden while Search
/// is set to Light, unless it is on, so whoever turned it on can always find
/// it to turn it off. On the model only.
@MainActor
final class DuskSwitchTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testOnlyExplicitSiteOverridesSurviveRecreatingOneAppearance() {
        let store = isolatedSettings()
        let other = isolatedSettings()
        func appearance(in settings: UserDefaults) -> Dusk {
            Dusk(settings: settings, enabled: Just(true).eraseToAnyPublisher())
        }

        let first = appearance(in: store)
        first.saw("unlisted.example", dark: true)
        first.choose(false, for: "light.example", native: false)
        first.choose(true, for: "dark.example", native: true)
        first.pause(true)
        let restarted = appearance(in: store)
        XCTAssertEqual(restarted.sites, ["light.example": false, "dark.example": true])
        XCTAssertFalse(restarted.paused)
        XCTAssertTrue(appearance(in: other).sites.isEmpty)

        restarted.choose(true, for: "light.example", native: false)
        restarted.choose(false, for: "dark.example", native: true)
        XCTAssertTrue(appearance(in: store).sites.isEmpty)
        XCTAssertEqual(first.sites.count, 2)
    }

    func testShownInLightOnlyWhileOn() throws {
        let prefs = isolatedPreferences()
        let item = try XCTUnwrap(SettingsIndex.item("pages.dusk"))
        prefs.look = .dark
        XCTAssertTrue(SettingsIndex.applies(item, prefs), "dark: there to turn on")
        prefs.look = .light
        XCTAssertFalse(SettingsIndex.applies(item, prefs), "light and off: nothing to turn on")
        prefs.darkensPages = true
        XCTAssertTrue(SettingsIndex.applies(item, prefs), "light and on: shown, so it can be turned off")
    }

    /// #2617: ⇧⌘D on a site dark by itself darkened it, and ⇧⌘D again did
    /// nothing. Taken back, the choice is forgotten and the site is unsure
    /// again, and a darkened page there is let go rather than passed by.
    func testTakenBackOnADarkSiteLetsGo() {
        XCTAssertTrue(Dusk.letsGoUnsure(dusked: true, shy: false, native: true))
        XCTAssertFalse(Dusk.letsGoUnsure(dusked: false, shy: false, native: true), "not darkened: looked at as before")
        XCTAssertFalse(Dusk.letsGoUnsure(dusked: true, shy: false, native: false), "measured light: stays darkened")
        XCTAssertFalse(Dusk.letsGoUnsure(dusked: true, shy: false, native: nil), "not measured yet: looked at")
        XCTAssertFalse(Dusk.letsGoUnsure(dusked: true, shy: true, native: true), "a private tab's ⇧⌘D is its own")
    }
}
