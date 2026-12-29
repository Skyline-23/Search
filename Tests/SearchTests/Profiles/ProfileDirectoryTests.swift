import Combine
import WebKit
import XCTest
@testable import Search

/// Use real WebKit identities without opening the user's persistent stores.
@MainActor
final class ProfileFixture: WebsiteDataAccess, LibraryFiles, ProfileStorage, SpaceStorage, ProfileDeleting {
    let prefix = UUID().uuidString
    let personal = WKWebsiteDataStore.nonPersistent()
    var settings: UserDefaults
    var saved: [Space]
    var profiles: [Profile] = [.personal]
    var erased = [UUID]()
    var wiped = [UUID]()
    var removed = [String]()
    var announcements = [[Space]]()
    var acceptsSave = true

    init(_ spaces: [Space], settings: UserDefaults = Store.settings) {
        saved = spaces
        self.settings = settings
    }

    func create(_ id: UUID) -> WKWebsiteDataStore { .nonPersistent() }
    func attach(_ store: WKWebsiteDataStore, profile: UUID) {}
    func isPersonal(_ id: UUID) -> Bool { false }
    func wipe(_ store: WKWebsiteDataStore, id: UUID) { wiped.append(id) }
    func erase(_ store: WKWebsiteDataStore?, id: UUID) { erased.append(id) }
    func openHistory(_ file: String) -> History { History(file: prefix + file, read: { _ in nil }) }
    func openBookmarks(_ file: String) -> Bookmarks { Bookmarks(file: prefix + file, settings: settings, changes: NotificationCenter()) }
    func remove(_ file: String) { removed.append(file) }

    private var receipt: AnyCancellable?
    var reads = 0
    func loadProfiles() -> [Profile] { profiles }
    func saveProfiles(_ profiles: [Profile]) { self.profiles = profiles }
    func loadLayout() -> SpaceLayout {
        reads += 1
        return SpaceLayout(saved: saved, profiles: profiles, moved: true)
    }

    func saveSpaces(_ spaces: [Space]) -> Bool {
        guard acceptsSave else { return false }
        saved = spaces
        return true
    }

    func remove(_ id: UUID) { XCTFail("Unexpected profile removal") }

    func make() -> ProfileDirectory {
        let directory = ProfileDirectory(websites: WebsiteStores(data: self), libraries: ProfileLibraries(files: self),
                                         storage: self, deletion: self)
        receipt = directory.changes.sink { [weak self] in self?.announcements.append($0) }
        return directory
    }
}

@MainActor
final class ProfileDirectoryTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testWindowsShareOneReadAcrossProfilesButRestoreSeesFreshData() {
        let id = UUID()
        var second = Space(id: UUID(), name: "Home", colour: 3, profile: id)
        let fixture = ProfileFixture([.first(), second])
        let directory = fixture.make()
        let home = directory.dependencies(for: Space.firstID)
        let work = directory.dependencies(for: second.id)
        XCTAssertEqual(home.spaces(), [.first()])
        XCTAssertEqual(work.spaces(), [second])
        XCTAssertEqual(fixture.reads, 1)
        second.name = "Updated"
        var seen = 0
        let receipt = directory.changes.sink { _ in
            for _ in 0..<12 {
                XCTAssertEqual(home.spaces(), [.first()])
                XCTAssertEqual(work.spaces(), [second])
            }
            seen += 1
        }
        defer { receipt.cancel() }
        directory.replace([.first(), second])
        XCTAssertEqual(seen, 1)
        XCTAssertEqual(fixture.reads, 2)
        fixture.saved = [.first()]
        XCTAssertEqual(work.spaces(), [second])
        XCTAssertTrue(directory.spaces(of: id).isEmpty)
        XCTAssertEqual(fixture.reads, 3)
        directory.profiles.rename(Profile.personalID, to: "Home")
        XCTAssertTrue(work.spaces().isEmpty)
        XCTAssertEqual(fixture.reads, 4)
    }

    func testAddingAHomePublishesOnlyInTheOwningApplication() {
        let left = ProfileFixture([.first()]), right = ProfileFixture([.first()])
        let directory = left.make(), other = right.make()
        let profile = directory.profiles.add(named: "Work")
        XCTAssertEqual(left.profiles.last, profile)
        XCTAssertEqual(left.announcements.count, 1)
        XCTAssertEqual(left.announcements.first?.last?.id, profile.home)
        XCTAssertEqual(directory.profile(of: profile.home), profile.id)
        XCTAssertTrue(right.announcements.isEmpty)
        XCTAssertEqual(other.profiles.list, [.personal])
        XCTAssertNil(other.known[profile.home])
    }

    func testSharingChangesNeverRetireTheProfileOrASibling() {
        let profile = UUID()
        var space = Space(id: UUID(), name: "Local", colour: 1, sharesSignIns: false, profile: profile)
        let sibling = Space(id: UUID(), name: "Work", colour: 2, sharesSignIns: true, profile: profile)
        let other = Space(id: UUID(), name: "Other", colour: 3, sharesSignIns: false)
        let fixture = ProfileFixture([.first(), space, sibling, other])
        let directory = fixture.make()
        let window = directory.dependencies(for: sibling.id)
        let shared = directory.store(for: sibling.id)
        let history = window.mainHistory()
        XCTAssertTrue(shared === directory.websites.profile(profile))
        XCTAssertTrue(window.history(of: shared) === history)
        XCTAssertTrue(directory.ownStores(of: profile).isEmpty)
        let local = directory.store(for: space.id)
        let separate = window.history(of: local)
        XCTAssertFalse(shared === local)
        XCTAssertFalse(history === separate)
        XCTAssertEqual(directory.ownStores(of: profile).map(\.id), [space.id])
        XCTAssertEqual(directory.histories(of: profile).count, 2)
        XCTAssertEqual(directory.stores(of: profile).count, 2)
        XCTAssertNil(directory.profile(of: local))

        space.sharesSignIns = true
        directory.save([space, sibling], profile: profile)
        directory.clearSeparateStore(space.id)
        XCTAssertEqual(fixture.wiped, [space.id])
        XCTAssertTrue(separate.retired)
        XCTAssertTrue(directory.store(for: space.id) === shared)
        XCTAssertTrue(window.history(space.id) === history)
        XCTAssertTrue(directory.ownStores(of: profile).isEmpty)
        XCTAssertEqual(directory.stores(of: profile).count, 1)
        XCTAssertEqual(directory.spaces(of: Profile.personalID), [.first(), other])
        XCTAssertEqual(fixture.announcements, [fixture.saved])
        directory.eraseSpace(space.id)
        XCTAssertTrue(history === window.history(sibling.id))
        XCTAssertFalse(history.retired)
        XCTAssertFalse(window.bookmarks.retired)
        XCTAssertTrue(window.bookmarks === directory.libraries.bookmarks(profile))
        XCTAssertTrue(shared === directory.store(for: sibling.id))
        XCTAssertEqual(fixture.erased, [space.id])
    }

    func testEqualIdentifiersInTwoApplicationsRemainIndependent() {
        let profile = UUID()
        let space = Space(id: UUID(), name: "Work", colour: 1, sharesSignIns: true, profile: profile)
        let a = ProfileFixture([.first(), space]), b = ProfileFixture([.first(), space])
        let one = a.make(), two = b.make()
        let first = isolatedWindows { $0.directory = one }
        let second = isolatedWindows { $0.directory = two }
        let left = first.application.window(for: WindowRecord(space: space.id), in: first).profile
        let right = second.application.window(for: WindowRecord(space: space.id), in: second).profile
        let history = left.mainHistory(), other = right.mainHistory()
        let store = two.store(for: space.id)
        XCTAssertFalse(one.store(for: space.id) === store)
        XCTAssertFalse(history === other)
        XCTAssertFalse(left.bookmarks === right.bookmarks)
        one.libraries.retire(profile: profile)
        one.websites.eraseProfile(profile)
        XCTAssertEqual(a.erased, [profile])
        XCTAssertTrue(history.retired)
        XCTAssertTrue(left.bookmarks.retired)
        XCTAssertFalse(right.bookmarks.retired)
        XCTAssertFalse(other.retired)
        XCTAssertTrue(right.mainHistory() === other)
        XCTAssertTrue(two.store(for: space.id) === store)
        XCTAssertTrue(b.erased.isEmpty)
    }

    func testRejectedChangeLeavesBothLookupsAndRowCacheAlone() {
        let space = Space(id: UUID(), name: "Work", colour: 2, sharesSignIns: false)
        let fixture = ProfileFixture([.first(), space])
        let directory = fixture.make()
        let id = Profile.personalID
        XCTAssertTrue(directory.ownsStore(space.id))
        XCTAssertEqual(directory.rows.spaces(for: id), fixture.saved)
        var moved = space
        moved.sharesSignIns = true
        fixture.acceptsSave = false
        directory.replace([moved, .first()])
        XCTAssertTrue(directory.ownsStore(space.id))
        XCTAssertEqual(directory.rows.spaces(for: id), [.first(), space])
        XCTAssertTrue(fixture.announcements.isEmpty)
        fixture.acceptsSave = true
        directory.replace([moved, .first()])
        XCTAssertFalse(directory.ownsStore(space.id))
        XCTAssertEqual(directory.rows.spaces(for: id), [moved, .first()])
    }

    func testPersonalAndUnopenedOwnersHaveDifferentDeletionRules() {
        let fixture = ProfileFixture([.first()])
        let directory = fixture.make()
        let history = directory.history(for: Space.firstID)
        let bookmarks = directory.libraries.bookmarks(Profile.personalID)
        directory.libraries.retire(profile: Profile.personalID)
        directory.websites.eraseProfile(Profile.personalID)
        directory.eraseSpace(Space.firstID)
        directory.clearSeparateStore(Space.firstID)
        XCTAssertTrue(fixture.erased.isEmpty && fixture.wiped.isEmpty && fixture.removed.isEmpty)
        XCTAssertTrue(directory.store(for: Space.firstID) === fixture.personal)
        XCTAssertFalse(history.retired || bookmarks.retired)

        let id = UUID()
        directory.libraries.forgetHistory(of: .space(id))
        directory.libraries.retire(profile: id)
        XCTAssertEqual(fixture.removed, [
            "history-space-\(id.uuidString).json", "history-\(id.uuidString).json", "bookmarks-\(id.uuidString).json"
        ])
    }

    func testLegacyHomeSharesUnlessExplicitlySignedOut() {
        let id = UUID()
        let home = Space(id: UUID(), name: "Original", colour: 3, profile: id)
        let own = Space(id: UUID(), name: "Separate", colour: 4, sharesSignIns: false, profile: id)
        let fixture = ProfileFixture([.first(), home, own])
        fixture.profiles.append(Profile(id: id, name: "Work", home: home.id))
        let directory = fixture.make()
        XCTAssertFalse(directory.ownsStore(home.id))
        XCTAssertTrue(directory.ownsStore(own.id))
        let web = directory.store(for: own.id)
        let history = directory.history(for: own.id)
        directory.profiles.rehome(id, to: own.id)
        XCTAssertTrue(directory.ownsStore(own.id))
        XCTAssertTrue(directory.history(for: own.id) === history)
        XCTAssertTrue(directory.store(for: own.id) === web)
        XCTAssertFalse(directory.store(for: own.id) === directory.websites.profile(id))
    }

    @MainActor
    private final class Cleanup: ProfileCleanup {
        let fixture: ProfileFixture
        var steps = [String]()
        var erased = [UUID]()
        var savedAtRemoval = [[Space]]()
        var backups = [UUID]()
        var profiles = [UUID]()

        init(_ fixture: ProfileFixture) { self.fixture = fixture }

        func discardPanels() { steps.append("panels") }

        func eraseSpace(_ id: UUID) {
            savedAtRemoval.append(fixture.saved)
            erased.append(id)
            steps.append("space")
        }

        func eraseBackups(_ spaces: [UUID]) { backups = spaces; steps.append("backups") }
        func eraseExtensions(_ profile: UUID) { profiles.append(profile); steps.append("extensions") }
        func forgetSignIns(_ profile: UUID) { profiles.append(profile); steps.append("sign-ins") }
        func eraseClosedTabs(_ profile: UUID) { profiles.append(profile); steps.append("closed tabs") }
    }

    func testRemovalRevokesOnlyTheRequestedOwnersInOneApplication() {
        let id = UUID(), other = UUID()
        let home = Space(id: UUID(), name: "Home", colour: 1, sharesSignIns: true, profile: id)
        let own = Space(id: UUID(), name: "Local", colour: 2, sharesSignIns: false, profile: id)
        let sibling = Space(id: UUID(), name: "Other", colour: 3, sharesSignIns: true, profile: other)
        let fixture = ProfileFixture([.first(), home, own, sibling])
        let directory = fixture.make()
        let windows = isolatedWindows {
            $0.directory = directory
            $0.fetches = Fetches(lists: .transient())
        }
        let downloads = windows.application.fetches.lists
        let kept = downloads.list(for: other), leaving = downloads.list(for: id)
        let common = directory.history(for: home.id), local = directory.history(for: own.id)
        let siblingHistory = directory.history(for: sibling.id)
        let siblingStore = directory.store(for: sibling.id)
        let personal = directory.history(for: Space.firstID)
        let preferences = windows.application.defaults
        let key = "space.current.\(id.uuidString)"
        preferences.set(home.id.uuidString, forKey: key)
        let cleanup = Cleanup(fixture)
        let removal = ProfileRemoval(windows: windows, cleanup: cleanup)
        removal.remove(Profile.personalID)
        XCTAssertTrue(cleanup.steps.isEmpty)
        removal.remove(id)
        XCTAssertEqual(cleanup.steps, ["panels", "space", "space", "backups", "extensions", "sign-ins", "closed tabs"])
        XCTAssertEqual(cleanup.erased, [home.id, own.id])
        XCTAssertEqual(cleanup.savedAtRemoval, [[.first(), sibling], [.first(), sibling]])
        XCTAssertEqual(cleanup.backups, [home.id, own.id])
        XCTAssertEqual(cleanup.profiles, [id, id, id])
        XCTAssertEqual(fixture.erased, [own.id, id])
        XCTAssertTrue(local.retired && common.retired)
        XCTAssertFalse(personal.retired || siblingHistory.retired)
        XCTAssertTrue(siblingHistory === directory.history(for: sibling.id))
        XCTAssertTrue(siblingStore === directory.store(for: sibling.id))
        XCTAssertFalse(leaving.persists)
        XCTAssertTrue(kept.persists)
        XCTAssertNil(preferences.object(forKey: key))
    }
}
