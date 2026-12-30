import WebKit
import XCTest
@testable import Search

/// Settings › Auto-play, Safari's three choices (#2161): stored as the two
/// keys it always had, `media.click` for Never and `media.sound` for Allow
/// All, so the old switch turned on reads as Never and nothing moves for
/// anyone who never touched it.
@MainActor
final class AutoplayChoiceTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testDefaultIsStopMediaWithSound() {
        let prefs = reloadedPreferences()
        XCTAssertEqual(prefs.autoplay, .muted)
        XCTAssertEqual(testWindows.pageServices.configuration.playback, .audio)
    }

    func testOldSwitchOnReadsAsNever() {
        testWindows.preferences.store.removeObject(forKey: Preferences.soundKey)
        testWindows.preferences.store.set(true, forKey: Preferences.waitsKey)
        XCTAssertEqual(reloadedPreferences().autoplay, .never)
        XCTAssertEqual(testWindows.pageServices.configuration.playback, .all)
    }

    func testEachChoiceIsKeptAndSaysWhatWaits() {
        let prefs = reloadedPreferences()
        let expected: [(AutoplayChoice, WKAudiovisualMediaTypes)] = [(.all, []), (.never, .all), (.muted, .audio)]
        for (choice, waits) in expected {
            prefs.autoplay = choice
            XCTAssertEqual(reloadedPreferences().autoplay, choice)
            XCTAssertEqual(testWindows.pageServices.configuration.playback, waits, choice.title)
            XCTAssertTrue(SettingsIndex.apply("media.click", choice.rawValue, to: prefs))
            XCTAssertEqual(prefs.autoplay, choice)
        }
    }
}
