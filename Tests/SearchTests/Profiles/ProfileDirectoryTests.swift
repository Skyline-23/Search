import WebKit
import XCTest
@testable import Search

@MainActor
final class ProfileDirectoryTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// Use real WebKit identities without opening the user's persistent stores.
    @MainActor
    private final class Fixture {
        let personal = WKWebsiteDataStore.nonPersistent()
        var saved: [Space]
        var erased = [UUID]()
        var wiped = [UUID]()
        var removed = [String]()
        var announcements = [[Space]]()
        var acceptsSave = true

        init(_ spaces: [Space]) { saved = spaces }

        func make() -> ProfileDirectory {
            let prefix = UUID().uuidString
            let websites = WebsiteStores(
                personal: { self.personal }, create: { _ in .nonPersistent() },
                attach: { _, _ in }, isPersonal: { _ in false },
                wipe: { _, id in self.wiped.append(id) },
                erase: { _, id in self.erased.append(id) }
            )
            let libraries = ProfileLibraries(
                history: { History(file: prefix + $0, read: { _ in nil }) },
                bookmarks: { Bookmarks(file: prefix + $0, changes: NotificationCenter()) },
                remove: { self.removed.append($0) }
            )
            return ProfileDirectory(
                websites: websites, libraries: libraries, profiles: { .shared },
                load: { SpaceLayout(saved: self.saved, profiles: [.personal], moved: true) },
                persist: { spaces in
                    guard self.acceptsSave else { return false }
                    self.saved = spaces
                    return true
                },
                announce: { self.announcements.append($0) }
            )
        }
    }

    func testSharingChangesNeverRetireTheProfileOrASibling() {
        let profile = UUID()
        var space = Space(id: UUID(), name: "Local", colour: 1, sharesSignIns: false, profile: profile)
        let sibling = Space(id: UUID(), name: "Work", colour: 2, sharesSignIns: true, profile: profile)
        let other = Space(id: UUID(), name: "Other", colour: 3, sharesSignIns: false)
        let fixture = Fixture([.first(), space, sibling, other])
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
        let a = Fixture([.first(), space]), b = Fixture([.first(), space])
        let one = a.make(), two = b.make()
        let first = isolatedWindows { $0.directory = one }
        let second = isolatedWindows { $0.directory = two }
        let left = first.application.profile(first.application.directory, space.id)
        let right = second.application.profile(second.application.directory, space.id)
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
        let fixture = Fixture([.first(), space])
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
        let fixture = Fixture([.first()])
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
}
