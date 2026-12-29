import XCTest
@testable import Search

/// Settings › Spaces & Pins › When Search opens (#1969): a picker over the old
/// Start with a fresh window switch, kept in start.fresh alone, so a choice
/// made with the switch stands and the launch, which reads that key,
/// follows the picker. Continue where you left off by default.
@MainActor
final class StartupModeTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testContinueWhereYouLeftOffByDefault() {
        let prefs = isolatedPreferences()
        XCTAssertEqual(prefs.startupMode, .continueLast)
        XCTAssertFalse(prefs.startsFresh)
    }

    func testTheOldSwitchesChoiceStands() {
        let store = isolatedSettings()
        store.set(true, forKey: Preferences.freshKey)
        XCTAssertEqual(isolatedPreferences(store: store).startupMode, .newTab)
        store.set(false, forKey: Preferences.freshKey)
        XCTAssertEqual(isolatedPreferences(store: store).startupMode, .continueLast)
    }

    func testThePickerWritesTheKeyTheLaunchReads() {
        let prefs = isolatedPreferences()
        let store = prefs.store
        prefs.startupMode = .newTab
        XCTAssertTrue(store.bool(forKey: Preferences.freshKey))
        XCTAssertTrue(prefs.startsFresh)
        XCTAssertEqual(isolatedPreferences(store: store).startupMode, .newTab)
        prefs.startupMode = .continueLast
        XCTAssertFalse(store.bool(forKey: Preferences.freshKey))
        XCTAssertEqual(isolatedPreferences(store: store).startupMode, .continueLast)
    }
}
