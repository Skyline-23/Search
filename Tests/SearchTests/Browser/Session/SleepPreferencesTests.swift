import XCTest
@testable import Search

@MainActor
final class SleepPreferencesTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testEachSweepReadsOnlyItsApplicationSettings() {
        let prefs = isolatedPreferences()
        let sibling = isolatedPreferences()
        XCTAssertEqual(prefs.sleepPace, .normal)
        prefs.sleepPace = .later
        prefs.lightMotion = false
        XCTAssertEqual(prefs.idleWait(lowPower: true), 7200)
        let restored = isolatedPreferences(store: prefs.store)
        XCTAssertEqual(restored.idleWait(lowPower: true), 7200)
        restored.lightMotion = true
        XCTAssertEqual(restored.idleWait(lowPower: true), 600)
        XCTAssertEqual(restored.idleWait(lowPower: false), 7200)
        restored.store.set(42.0, forKey: "sleep.after")
        XCTAssertEqual(restored.idleWait(lowPower: true), 42)
        XCTAssertEqual(sibling.idleWait(lowPower: false), 1800)
        XCTAssertNil(sibling.store.object(forKey: "sleep.after"))
    }
}
