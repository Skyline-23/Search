import Combine
import XCTest
@testable import Search

/// Exercise the Mac adapters with no running account, device ID or remote.
@MainActor
final class SyncLibraryTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testBothSyncEnginesHearOnlyEditsFromTheirOwnRegistry() {
        let first = isolatedWindows()
        let second = isolatedWindows()
        let left = SyncLibrary(windows: first, preferences: first.preferences, directory: first.directory)
        var folder = 0, cloud = 0, unrelated = 0
        let local = left.edits.sink { folder += 1 }
        let one = first.synchronization.activity.events.sink { if case .edit = $0 { cloud += 1 } }
        let two = second.synchronization.activity.events.sink { if case .edit = $0 { unrelated += 1 } }
        defer { local.cancel(); one.cancel(); two.cancel() }
        first.directory.save([.first()], profile: Profile.personalID)
        XCTAssertEqual(folder, 1)
        let pin = PinDef(id: UUID(), letter: "A", home: "https://example.test", title: "A")
        first.pins.adopt([Space.firstID: [pin]], in: [Space.firstID], shared: [], profile: Profile.personalID)
        XCTAssertEqual(folder, 2)
        let bookmarks = first.directory.libraries.bookmarks(Profile.personalID)
        _ = bookmarks.add(address: "https://example.test/", title: "A")
        XCTAssertEqual(folder, 3)
        first.preferences.objectWillChange.send()
        XCTAssertEqual(folder, 4)
        XCTAssertEqual(cloud, folder)
        XCTAssertEqual(unrelated, 0)
        one.cancel()
        second.directory.save([.first()], profile: Profile.personalID)
        XCTAssertEqual(unrelated, 1)
        first.directory.save([.first()], profile: Profile.personalID)
        XCTAssertEqual(folder, 5)
        XCTAssertEqual(cloud, 4)
        XCTAssertEqual(unrelated, 1)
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
        let mac = first.synchronization.mac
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
        let mine = left.synchronization.mac
        let theirs = right.synchronization.mac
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
        windows.synchronization.mac.adopt(spaces: [.first()], removing: true)
        XCTAssertEqual(fixture.saved, [.first(), space])
        XCTAssertNotNil(windows.sessions.readIfPresent(space.id))
        XCTAssertNotNil(windows.twins.row(space.id))
        XCTAssertEqual(windows.pins.defs(space.id), [pin])
        XCTAssertTrue(fixture.erased.isEmpty)
    }

    func testMenusAndWelcomeCanReadCloudStateWithoutCreatingFolderIdentities() throws {
        let left = isolatedWindows()
        let right = isolatedWindows()
        let cloud = left.synchronization.cloud
        XCTAssertTrue(cloud === left.synchronization.cloud)
        XCTAssertFalse(cloud === right.synchronization.cloud)
        XCTAssertNil(left.preferences.store.string(forKey: Sync.deviceKey))
        XCTAssertNil(right.preferences.store.string(forKey: Sync.deviceKey))

        SyncDefault.welcomeLeft(sync: true, handoff: true, prefs: left.preferences, icloud: cloud)
        XCTAssertTrue(cloud.on)
        XCTAssertFalse(cloud.isScheduled)
        XCTAssertFalse(right.synchronization.cloud.on)
        XCTAssertNil(right.preferences.store.object(forKey: ICloudSync.onKey))
        XCTAssertNil(left.preferences.store.string(forKey: Sync.deviceKey))
        XCTAssertNotEqual(left.synchronization.folder.device, right.synchronization.folder.device)
        XCTAssertEqual(left.synchronization.folder.device, left.preferences.store.string(forKey: Sync.deviceKey))
        XCTAssertEqual(left.synchronization.mac.deviceName, "Test Mac")
    }

    func testStoppingFolderSyncRemovesOnlyItsOwnAgreementAndDeviceFiles() throws {
        let files = FileManager.default
        let root = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        let shared = root.appendingPathComponent("shared")
        let scope = shared.appendingPathComponent(Sync.inside).appendingPathComponent("app")
        for directory in [first, second, scope] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let left = isolatedWindows(folder: first)
        let right = isolatedWindows(folder: second)
        let mine = left.synchronization.folder
        let theirs = right.synchronization.folder
        mine.turnOn(shared)
        theirs.turnOn(shared)
        defer { theirs.turnOff() }
        let agreement = first.appendingPathComponent("sync-app.json")
        let sibling = second.appendingPathComponent("sync-app.json")
        let device = scope.appendingPathComponent(mine.device + ".json")
        let other = scope.appendingPathComponent(theirs.device + ".json")
        let record = Data("{}".utf8)
        for file in [agreement, sibling, device, other] { try record.write(to: file) }
        mine.turnOff()
        XCTAssertFalse(files.fileExists(atPath: agreement.path))
        XCTAssertFalse(files.fileExists(atPath: device.path))
        XCTAssertEqual(try Data(contentsOf: sibling), record)
        XCTAssertEqual(try Data(contentsOf: other), record)
        XCTAssertNil(left.preferences.store.object(forKey: Sync.folderKey))
        XCTAssertEqual(right.preferences.store.string(forKey: Sync.folderKey), shared.path)
        XCTAssertTrue(theirs.on)
    }

    func testCopiesAndProfileUpdatesStayWithTheirOwner() throws {
        let one = isolatedApplication()
        let two = isolatedApplication()
        let first = Browsers.isolated(application: one)
        let other = Browsers.isolated(application: two)
        try first.synchronization.mac.backUpBookmarks([], lost: 4)
        XCTAssertEqual((one.sync.copies as? TestBookmarkCopies)?.losses, [4])
        XCTAssertEqual((two.sync.copies as? TestBookmarkCopies)?.losses, [])
        let work = first.directory.profiles.add(named: "Work")
        let before = first.directory.spaces(of: Profile.personalID)
        let pages = first.directory.spaces(of: work.id)
        let local = Space(id: UUID(), name: "Research", colour: 2, profile: work.id)
        let received = SyncItems.spaces(pages + [local])
        let library = SyncLibrary(windows: first, preferences: first.preferences, directory: first.directory)
        let snapshot = library.snapshot(work)
        library.adopt(snapshot.applying(received), replacing: snapshot.spaces)
        XCTAssertEqual(first.directory.spaces(of: work.id).map(\.id), (pages + [local]).map(\.id))
        XCTAssertEqual(first.directory.spaces(of: Profile.personalID), before)
        XCTAssertEqual(other.directory.profiles.list.map(\.id), [Profile.personalID])
        XCTAssertEqual(first.synchronization.mac.spaces(), before)
    }
}
