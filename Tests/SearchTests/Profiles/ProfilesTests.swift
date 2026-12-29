import AppKit
import XCTest
@testable import Search

/// Profiles (Profiles.swift): what each keeps apart in its files — its
/// spaces, its pins every space shows, its history — and what an older
/// Search finds there. WebKit stores are left to Tests/profiles.py, which
/// runs a hidden probe: made here they would land in xctest's own container.
@MainActor
final class ProfilesTests: ProfileFileTestCase {
    override class func setUp() {
        super.setUp()
        TestWorld.enter()
    }

    private func def(_ letter: String) -> PinDef {
        PinDef(id: UUID(), letter: letter, home: "https://\(letter.lowercased()).example/", title: letter)
    }

    func testSharedPinsKeepEachProfileApartAndPersonalWhereItWas() throws {
        let other = UUID()
        let mine = [def("A")], theirs = [def("B")]
        let data = try XCTUnwrap(Pins.encode(bySpace: [:], shared: mine, others: [other: theirs]))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        // Personal's under "shared", as 1.0.4 to 1.0.6 wrote and read them.
        XCTAssertNotNil(raw["shared"])
        XCTAssertNotNil(raw["shared:\(other.uuidString)"])
        let lists = Pins.sharedLists(data)
        XCTAssertEqual(lists[Profile.personalID], mine)
        XCTAssertEqual(lists[other], theirs)
        // An older reader takes the other profile's key for no space.
        XCTAssertEqual(Pins.decode(data)?.shared, mine)
        XCTAssertEqual(Pins.decode(data)?.bySpace.isEmpty, true)
    }

    func testSpacesFromBeforeProfilesAreAllPersonal() throws {
        let work = Space(id: UUID(), name: "Work", colour: 0, sharesSignIns: false)
        testWindows.directory.replace([Space(id: Space.firstID, name: "Personal", colour: 0), work])
        XCTAssertEqual(testWindows.directory.spaces(of: Profile.personalID).map(\.id), [Space.firstID, work.id])
        // A space with sign-ins of its own keeps them, inside Personal.
        XCTAssertEqual(testWindows.directory.known[work.id]?.sharesSignIns, false)
        XCTAssertEqual(testWindows.directory.profile(of: work.id), Profile.personalID)
        // Nothing written about profiles until there is a second one.
        XCTAssertFalse(FileManager.default.fileExists(atPath: testFolder.appendingPathComponent("profiles.json").path))
        XCTAssertEqual(ProfileFiles(folder: testFolder, backups: nil).readProfiles().map(\.id), [Profile.personalID])
    }

    func testTheHomeSpaceCanBeMovedAndTheOrderSurvives() throws {
        testWindows.preferences.store.removeObject(forKey: "spaces.orderKept")
        let work = Space(id: UUID(), name: "Work", colour: 0, sharesSignIns: false)
        // A file from before the order was kept had the home first.
        testWindows.directory.replace([Space.first(), work])
        XCTAssertEqual(testWindows.directory.spaces(of: Profile.personalID).map(\.id), [Space.firstID, work.id])

        // The user's first reorder is written in that order and marks the
        // setting; a later read must not put the special first space back.
        testWindows.preferences.store.set(true, forKey: "spaces.orderKept")
        testWindows.directory.replace([work, Space.first()])
        XCTAssertEqual(testWindows.directory.spaces(of: Profile.personalID).map(\.id), [work.id, Space.firstID])
    }

    func testSettingsProfileMovesPersistAndChangeMergedSpaceOrder() {
        let orderKept = testWindows.preferences.store.object(forKey: "spaces.orderKept")
        defer { testWindows.preferences.store.set(orderKept, forKey: "spaces.orderKept") }
        let made = testWindows.directory.profiles.add(named: "Ordered profile")
        defer { testWindows.directory.profiles.delete(made.id) }
        let second = Space(id: UUID(), name: "Second", colour: 0, profile: made.id)
        testWindows.directory.replace(testWindows.directory.allSpaces() + [second])
        let prefs = testWindows.preferences
        let oneWindow = prefs.profilesInOneWindow
        defer { prefs.profilesInOneWindow = oneWindow }
        prefs.profilesInOneWindow = true
        let browser = testWindows.makeWindow(record: WindowRecord(space: Space.firstID))
        defer { browser.closeAll() }

        let before = testWindows.directory.profiles.list.map(\.id)
        testWindows.directory.profiles.move(made.id, by: -1)
        var expected = before
        expected.swapAt(expected.count - 1, expected.count - 2)
        XCTAssertEqual(testWindows.directory.profiles.list.map(\.id), expected)
        XCTAssertEqual(ProfileFiles(folder: testFolder, backups: nil).readProfiles().map(\.id), expected)
        let expectedSpaces = expected.flatMap { testWindows.directory.spaces(of: $0).map(\.id) }
        XCTAssertEqual(browser.everySpace.map(\.id), expectedSpaces)
    }

    func testAFileWithoutTheFirstSpaceStillLeavesItsHomeReachable() throws {
        testWindows.preferences.store.removeObject(forKey: "spaces.orderKept")
        let work = Space(id: UUID(), name: "Work", colour: 0, sharesSignIns: false)
        testWindows.directory.replace([work])
        let spaces = testWindows.directory.spaces(of: Profile.personalID)
        XCTAssertEqual(spaces.map(\.id), [Space.firstID, work.id])
        XCTAssertTrue(spaces.contains { $0.id == Space.firstID })
    }

    func testDuplicateHomeEntriesKeepOneHomeInItsChosenPlace() {
        let home = Space(id: Space.firstID, name: "Personal renamed", colour: 1)
        let duplicate = Space(id: Space.firstID, name: "Stray", colour: 2)
        let work = Space(id: UUID(), name: "Work", colour: 0)
        for marked in [false, true] {
            testWindows.preferences.store.set(marked, forKey: "spaces.orderKept")
            for saved in [[home, work, duplicate], [work, home, duplicate]] {
                testWindows.directory.replace(saved)
                let loaded = testWindows.directory.spaces(of: Profile.personalID)
                let expected = saved[0].isFirst ? [Space.firstID, work.id] : [work.id, Space.firstID]
                XCTAssertEqual(loaded.map(\.id), expected)
                XCTAssertEqual(loaded.filter(\.isFirst).count, 1)
                XCTAssertEqual(loaded.first(where: \.isFirst)?.name, home.name)
            }
        }
    }

    func testAnExistingOrderedFileIsNotRewrittenByTheNewReader() throws {
        testWindows.preferences.store.removeObject(forKey: "spaces.orderKept")
        let work = Space(id: UUID(), name: "Work", colour: 0, sharesSignIns: false)
        let another = testWindows.directory.profiles.add(named: "Elsewhere")
        defer { testWindows.directory.profiles.delete(another.id) }
        let elsewhere = try XCTUnwrap(testWindows.directory.spaces(of: another.id).first)
        // The old reader always put the home first. A second profile's home
        // moved within its own block shows that the old writer had persisted
        // a user's order, which this reader must keep.
        let anotherSecond = Space(id: UUID(), name: "Elsewhere Two", colour: 0,
                                  sharesSignIns: true, profile: another.id)
        testWindows.directory.replace([Space.first(), work, anotherSecond, elsewhere])
        XCTAssertEqual(testWindows.directory.spaces(of: Profile.personalID).map(\.id), [Space.firstID, work.id])
        XCTAssertEqual(testWindows.directory.spaces(of: another.id).map(\.id), [anotherSecond.id, elsewhere.id])
    }

    func testAProfilesHomeSpaceIsHomeWhereverItSits() throws {
        let made = testWindows.directory.profiles.add(named: "Ordered")
        defer { testWindows.directory.profiles.delete(made.id) }
        let second = Space(id: UUID(), name: "Second", colour: 0,
                           sharesSignIns: true, profile: made.id)
        testWindows.directory.replace(testWindows.directory.allSpaces() + [second])
        testWindows.preferences.store.removeObject(forKey: "spaces.orderKept")
        let home = try XCTUnwrap(testWindows.directory.spaces(of: made.id).first { $0.id == made.home })
        var all = testWindows.directory.allSpaces().filter { $0.profileID != made.id }
        all += [second, home]
        testWindows.directory.replace(all)
        XCTAssertEqual(testWindows.directory.spaces(of: made.id).map(\.id), [second.id, made.home])
    }

    func testASpacesOffWindowOpensOnTheMovedHome() throws {
        testWindows.preferences.store.removeObject(forKey: "spaces.orderKept")
        let work = Space(id: UUID(), name: "Work", colour: 0, sharesSignIns: false)
        testWindows.directory.replace([work, Space.first()])
        let prefs = testWindows.preferences
        let previous = prefs.usesSpaces
        defer { prefs.usesSpaces = previous }
        prefs.usesSpaces = false
        let browser = testWindows.makeWindow(record: nil)
        defer { browser.closeAll() }
        XCTAssertEqual(browser.spaces.map(\.id), [work.id, Space.firstID])
        XCTAssertEqual(browser.spaceID, Space.firstID,
                       "with spaces off, the window must use the profile home, not the leftmost space")
    }

    func testANewProfileHasItsOwnSpacesHistoryAndBookmarks() throws {
        let made = testWindows.directory.profiles.add(named: "Raycast")
        defer { testWindows.directory.profiles.delete(made.id) }
        XCTAssertTrue(testWindows.directory.profiles.several)
        let theirs = testWindows.directory.spaces(of: made.id)
        XCTAssertEqual(theirs.map(\.id), [made.home])
        XCTAssertEqual(theirs.first?.sharesSignIns, true)
        XCTAssertFalse(testWindows.directory.spaces(of: Profile.personalID).contains { $0.id == made.home })
        XCTAssertEqual(testWindows.directory.profile(of: made.home), made.id)

        let url = try XCTUnwrap(URL(string: "https://only-raycast.example/"))
        testWindows.directory.libraries.history(.profile(made.id)).record(url, title: "Raycast only")
        XCTAssertTrue(testWindows.directory.libraries.history(.profile(made.id)).everything().contains { $0.url == url })
        XCTAssertFalse(testWindows.directory.libraries.history(.profile(Profile.personalID)).everything().contains { $0.url == url })
        XCTAssertFalse(testWindows.directory.libraries.history(.profile(Profile.personalID)).suggestions(for: "only-ray").contains { $0.url == url })
        XCTAssertFalse(testWindows.directory.libraries.bookmarks(made.id) === testWindows.directory.libraries.bookmarks(Profile.personalID))
    }

    func testDeletingAProfileTakesItsSpacesAndFiles() throws {
        let made = testWindows.directory.profiles.add(named: "Gone")
        let url = try XCTUnwrap(URL(string: "https://gone.example/"))
        testWindows.directory.libraries.history(.profile(made.id)).record(url, title: "Gone")
        testWindows.directory.libraries.history(.profile(made.id)).settle()
        testWindows.directory.profiles.delete(made.id)
        testWindows.journals.writer.drain()
        // The save waits a moment (History.save); it must not bring the file back.
        let pause = expectation(description: "save window")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { pause.fulfill() }
        wait(for: [pause], timeout: 4)
        testWindows.journals.writer.drain()
        XCTAssertFalse(testWindows.directory.profiles.list.contains { $0.id == made.id })
        XCTAssertTrue(testWindows.directory.spaces(of: made.id).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: testFolder.appendingPathComponent("history-\(made.id.uuidString).json").path))
        XCTAssertFalse(testWindows.directory.libraries.history(.profile(made.id)).everything().contains { $0.url == url }, "a deleted profile's history is not read back")
    }

    func testProfileTargetsAreReleasedWithTheirMenuItems() throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }

        weak var target: NSObject?
        try autoreleasepool {
            let item = try XCTUnwrap(ProfileMenu.items(for: browser).last)
            target = try XCTUnwrap(item.target as? NSObject)
            let another = try XCTUnwrap(ProfileMenu.items(for: browser).last)
            XCTAssertTrue(target === item.target)
            XCTAssertFalse(target === another.target)
            XCTAssertNotNil(item.target)
        }
        XCTAssertNil(target)
    }

    func testManageProfilesMenuOpensSpacesSettings() throws {
        let savedPage = testWindows.preferences.store.object(forKey: "settings.page")
        defer { testWindows.preferences.store.set(savedPage, forKey: "settings.page") }
        let made = testWindows.directory.profiles.add(named: "Work")
        defer { testWindows.directory.profiles.delete(made.id) }
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }

        let settingsTab = browser.show(InternalPage(.settings, SettingsPanel.Page.general.rawValue))
        browser.tabSettings.queries[settingsTab.id] = "dark"

        let menu = NSMenu()
        for entry in ProfileMenu.items(for: browser) { menu.addItem(entry) }
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(Array(titles.suffix(2)), ["New Profile…", "Manage Profiles…"])

        let item = try XCTUnwrap(menu.items.first { $0.title == "Manage Profiles…" })
        _ = (item.target as? NSObject)?.perform(item.action)

        XCTAssertTrue(browser.tuning)
        XCTAssertEqual(browser.settingsPage, .spaces)
        XCTAssertEqual(browser.active?.page, InternalPage(.settings, SettingsPanel.Page.spaces.rawValue))
        XCTAssertNil(browser.tabSettings.queries[settingsTab.id])
    }
}
