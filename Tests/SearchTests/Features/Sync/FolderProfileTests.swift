import FolderSync
import XCTest
@testable import Search

@MainActor
final class FolderProfileTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testPreparingAReplacementDoesNotTouchTheLibraryOrAnotherProfile() throws {
        let app = isolatedWindows()
        let library = SyncLibrary(windows: app, preferences: app.preferences, directory: app.directory)
        let work = app.directory.profiles.add(named: "Office")
        let sibling = library.snapshot(work)
        let personal = Profile.personal
        let old = Space(id: UUID(), name: "Old", colour: 1)
        let added = Space(id: UUID(), name: "New", colour: 2)
        XCTAssertTrue(app.directory.save([.first(), old], profile: personal.id))
        app.sessions.write(old.id, Session.Shape(tabs: [], active: 0), true)
        let link = try XCTUnwrap(URL(string: "https://sync.example.test/"))
        let bookmark = Bookmark.site("Example", link)
        var mail = PinDef(id: UUID(), letter: "M", home: link.absoluteString, title: "Mail", name: nil)
        let folder = PinFolder(id: UUID(), name: "Local", collapsed: true)
        mail.folder = folder.id
        let space = Space.firstID
        app.pins.setFolders(space, [folder], from: nil)
        app.pins.adopt([space: [mail]], in: [space], shared: [], profile: personal.id)
        let local = library.snapshot(personal)
        let original = local.items(base: [:])
        var incoming = SyncItems.spaces([.first(), added])
        incoming.merge(SyncItems.bookmarks([bookmark])) { a, _ in a }
        let updated = PinFolder(id: folder.id, name: "Renamed")
        incoming.merge(SyncItems.pinFolders([space: [updated]])) { a, _ in a }
        let shared = PinDef(id: UUID(), letter: "S", home: link.absoluteString, title: "Shared", name: nil)
        incoming.merge(SyncItems.pins(bySpace: [space: [mail]], shared: [shared], base: original)) { a, _ in a }
        let result = local.applying(incoming)
        XCTAssertEqual(library.snapshot(personal), local)
        XCTAssertNotNil(app.sessions.readIfPresent(old.id))
        XCTAssertEqual(result.folders[space]?.first?.name, "Renamed")
        XCTAssertEqual(result.folders[space]?.first?.collapsed, true)
        XCTAssertEqual(result.bySpace[space], [mail])
        XCTAssertEqual(result.shared, [shared])
        XCTAssertEqual(result.bookmarks, [bookmark])

        library.adopt(result, replacing: local.spaces)
        XCTAssertEqual(library.snapshot(personal), result)
        XCTAssertEqual(library.snapshot(work), sibling)
        XCTAssertNil(app.sessions.readIfPresent(old.id))
        XCTAssertEqual(try XCTUnwrap(app.sessions as? TestSessionRows).removals.map(\.space), [old.id])
    }
}
