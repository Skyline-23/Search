import XCTest
@testable import Search

/// The space's name above the tabs (#2156): off unless asked for, kept as
/// asked, and only drawn with spaces on.
@MainActor
final class SpaceHeadingTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testOffByDefaultAndOnlyWithSpaces() {
        let store = isolatedSettings()
        let prefs = isolatedPreferences(store: store)
        XCTAssertFalse(prefs.spaceHeading, "off unless turned on")
        XCTAssertFalse(prefs.showsSpaceHeading)

        prefs.spaceHeading = true
        XCTAssertTrue(isolatedPreferences(store: store).spaceHeading, "kept once turned on")
        prefs.usesSpaces = false
        XCTAssertFalse(prefs.showsSpaceHeading, "not without spaces")
        prefs.usesSpaces = true
        XCTAssertTrue(prefs.showsSpaceHeading)
    }
}
