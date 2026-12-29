import XCTest
@testable import Search

/// One button per space › Spaces of every profile (#2737).
@MainActor
final class SpaceButtonsEveryProfileTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testTheRowShowsThoseAroundTheOneOnScreen() {
        XCTAssertEqual(SpaceButtons.around(2, of: 4, room: 9), 0 ..< 4)
        XCTAssertEqual(SpaceButtons.around(0, of: 15, room: 5), 0 ..< 5)
        XCTAssertEqual(SpaceButtons.around(7, of: 15, room: 5), 5 ..< 10)
        XCTAssertEqual(SpaceButtons.around(14, of: 15, room: 5), 10 ..< 15)
        XCTAssertEqual(SpaceButtons.around(3, of: 15, room: 1), 3 ..< 4)
    }

    func testOffOrWithOneProfileTheRowIsThisProfiles() {
        let browser = testWindows.makeWindow(record: WindowRecord())
        let was = browser.prefs.spaceButtonsEveryProfile
        defer { browser.prefs.spaceButtonsEveryProfile = was; browser.closeAll() }
        for on in [false, true] {
            browser.prefs.spaceButtonsEveryProfile = on
            XCTAssertEqual(browser.buttonSpaces.map(\.id), browser.spaces.map(\.id))
            XCTAssertEqual(SpaceButtons.shown(for: browser).map(\.id), browser.spaces.map(\.id))
        }
    }

    /// Two profiles in one window: the row is the menu's list, never a
    /// stale one, and the private window's is empty. A press on the other
    /// profile's goes to that profile's window, with its sign-ins.
    func testEveryProfilesSpacesAsTheMenuHasThem() throws {
        let prefs = testWindows.preferences
        let was = (prefs.profilesInOneWindow, prefs.usesSpaces, prefs.spaceButtonsEveryProfile, prefs.spaceButtons, testWindows.preferences.motion.testReduceMotion)
        let made = testWindows.directory.profiles.add(named: "Row")
        let browser = testWindows.makeWindow(record: WindowRecord(space: Space.firstID))
        let secret = testWindows.makeWindow(record: WindowRecord(), privateWindow: true)
        var opened = [browser, secret]
        defer {
            for one in opened where testWindows.all.contains(where: { $0 === one }) { testWindows.discard(one) }
            (prefs.profilesInOneWindow, prefs.usesSpaces, prefs.spaceButtonsEveryProfile, prefs.spaceButtons, testWindows.preferences.motion.testReduceMotion) = was
            testWindows.directory.profiles.delete(made.id)
        }
        (prefs.profilesInOneWindow, prefs.usesSpaces, prefs.spaceButtonsEveryProfile, prefs.spaceButtons) = (true, true, true, true)
        testWindows.preferences.motion.testReduceMotion = true
        browser.tucked = true
        testWindows.open(browser, frame: NSRect(x: 0, y: 0, width: 900, height: 700))

        XCTAssertGreaterThan(browser.buttonSpaces.count, browser.spaces.count)
        XCTAssertEqual(browser.buttonSpaces, browser.everySpace)
        XCTAssertEqual(SpaceButtons.count(for: secret), 0)
        XCTAssertEqual(secret.buttonSpaces.map(\.id), secret.spaces.map(\.id), "no other profile's in the private window")

        // Renamed, one added, another home: what was read before isn't kept.
        var theirs = testWindows.directory.spaces(of: made.id)
        theirs[0].name = "Renamed"
        let added = Space(id: UUID(), name: "Added", colour: 0, sharesSignIns: true, profile: made.id)
        testWindows.directory.save(theirs + [added], profile: made.id)
        XCTAssertEqual(browser.buttonSpaces, browser.everySpace)
        XCTAssertTrue(browser.buttonSpaces.contains { $0.name == "Renamed" })
        testWindows.directory.profiles.rehome(made.id, to: added.id)
        XCTAssertEqual(browser.buttonSpaces, browser.everySpace)
        testWindows.directory.profiles.rehome(made.id, to: made.home)

        browser.goToSpace(made.home)
        let next = try XCTUnwrap(OneWindow.head(of: browser))
        opened.append(next)
        XCTAssertEqual(next.profileID, made.id)
        XCTAssertTrue(next.panelStore(next.spaceID) === testWindows.directory.store(for: made.home))
        XCTAssertFalse(next.panelStore(next.spaceID) === browser.panelStore(browser.spaceID))
    }
}
