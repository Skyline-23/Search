import XCTest
@testable import Search

/// Exercise the Mac adapters with no running account, device ID or remote.
@MainActor
final class SyncLibraryTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testICloudAdoptsOnlyPersonalInsideItsOwnApplication() throws {
        let first = isolatedWindows()
        let other = isolatedWindows()
        let work = first.directory.profiles.add(named: "Work")
        let sibling = first.directory.spaces(of: work.id)
        let site = Space(id: UUID(), name: "Recipes", colour: 1)
        let gone = Space(id: UUID(), name: "Old", colour: 2, sharesSignIns: false)
        for app in [first, other] {
            app.directory.save([.first(), gone], profile: Profile.personalID)
            app.sessions.write(gone.id, Session.Shape(tabs: [], active: 0), true)
            app.twins.set(gone.id, [], groups: [], from: nil)
        }
        let mac = MacSide(windows: first)
        mac.adopt(spaces: [.first(), site], removing: true)
        XCTAssertEqual(mac.spaces(), [.first(), site])
        XCTAssertEqual(first.directory.spaces(of: work.id), sibling)
        XCTAssertEqual(other.directory.spaces(of: Profile.personalID), [.first(), gone])
        XCTAssertNil(first.sessions.readIfPresent(gone.id))
        XCTAssertNotNil(other.sessions.readIfPresent(gone.id))
        XCTAssertNil(first.twins.row(gone.id))
        XCTAssertNotNil(other.twins.row(gone.id))
        let rows = try XCTUnwrap(first.sessions as? TestSessionRows)
        XCTAssertEqual(rows.removals.map(\.space), [gone.id])
        XCTAssertEqual(rows.removals.first?.reason, .bySync)
        XCTAssertTrue(first.preferences.store.bool(forKey: "spaces.orderKept"))
        XCTAssertNil(other.preferences.store.object(forKey: "spaces.orderKept"))
        mac.take(home: site.id)
        XCTAssertEqual(mac.home(), site.id)
        XCTAssertEqual(other.directory.profiles.profile(Profile.personalID).home, Space.firstID)
    }

    func testAnExplicitChoiceAndThePersonalBookmarksBelongToTheReceivingApp() throws {
        let left = isolatedWindows()
        let right = isolatedWindows()
        let mine = MacSide(windows: left)
        let theirs = MacSide(windows: right)
        left.preferences.usesSpaces = false
        left.preferences.listsPins = false
        mine.showSpaces()
        mine.showRows()
        XCTAssertFalse(left.preferences.usesSpaces)
        XCTAssertFalse(left.preferences.listsPins)
        right.preferences.store.removeObject(forKey: "spaces")
        right.preferences.store.removeObject(forKey: "pins.list")
        theirs.showSpaces()
        theirs.showRows()
        XCTAssertTrue(right.preferences.usesSpaces)
        XCTAssertTrue(right.preferences.listsPins)
        let page = Bookmark.site("Bookmarks", try XCTUnwrap(URL(string: "https://sync.example.test")))
        let before = theirs.bookmarks().map(\.id)
        mine.adopt(bookmarks: [page])
        XCTAssertEqual(mine.bookmarks().map(\.id), [page.id])
        XCTAssertEqual(theirs.bookmarks().map(\.id), before)
    }

    func testRejectedRemovalKeepsTheSpaceAndEveryLocalCopy() {
        let space = Space(id: UUID(), name: "Kept", colour: 1, sharesSignIns: false)
        let fixture = ProfileFixture([.first(), space], settings: isolatedSettings())
        let windows = isolatedWindows { $0.directory = fixture.make() }
        windows.sessions.write(space.id, Session.Shape(tabs: [], active: 0), true)
        windows.twins.set(space.id, [], groups: [], from: nil)
        let pin = PinDef(id: UUID(), letter: "P", home: "https://example.test", title: "Pinned")
        windows.pins.adopt([space.id: [pin]], in: [space.id], shared: [], profile: Profile.personalID)
        fixture.acceptsSave = false
        SyncLibrary(windows: windows).remove(space, from: Profile.personalID)
        XCTAssertEqual(fixture.saved, [.first(), space])
        XCTAssertNotNil(windows.sessions.readIfPresent(space.id))
        XCTAssertNotNil(windows.twins.row(space.id))
        XCTAssertEqual(windows.pins.defs(space.id), [pin])
        XCTAssertTrue(fixture.erased.isEmpty)
    }
}
