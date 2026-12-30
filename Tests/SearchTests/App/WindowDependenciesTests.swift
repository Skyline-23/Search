import Combine
import AppKit
import WebKit
import XCTest
@testable import Search

final class WindowStartTests: XCTestCase {
    func testUsesHomeWhenSpacesAreOffAndFirstSpaceWhenTheyAreOn() {
        let first = UUID(), home = UUID()
        XCTAssertEqual(WindowStart.space(in: [first, home], usesSpaces: false, home: home), home)
        XCTAssertEqual(WindowStart.space(in: [first, home], usesSpaces: true, home: home), first)
        XCTAssertEqual(WindowStart.space(in: [first], usesSpaces: false, home: home), first)
        XCTAssertEqual(WindowStart.space(in: [], usesSpaces: false, home: home), home)
        XCTAssertEqual(WindowStart.space(in: [], usesSpaces: true, home: home), Space.firstID)
    }
}

@MainActor
final class WindowDependenciesTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }

    func testIndependentApplicationsDoNotConsumeEachOthersFirstWindow() {
        let window = isolatedWindows().makeWindow(record: WindowRecord())
        defer { window.closeAll() }
        var starts = [String]()
        let one = FirstWindow()
        let two = FirstWindow()
        var subscriptions = Set<AnyCancellable>()
        one.first.sink { browser in
            starts.append("one")
            one.open(browser)
        }.store(in: &subscriptions)
        two.first.sink { _ in starts.append("two") }.store(in: &subscriptions)
        one.open(window)
        two.open(window)
        one.first.sink { _ in XCTFail("A late observer must not see an old window") }.store(in: &subscriptions)
        one.open(window)
        XCTAssertEqual(starts, ["one", "two"])
    }

    func testProfileStoresStaySharedButInputAndSelectionsArePerWindow() {
        let id = UUID()
        let home = Space(id: UUID(), name: "Home", colour: 3, profile: id)
        let windows = isolatedWindows { app in
            let fixture = ProfileFixture([.first(), home], settings: app.defaults)
            fixture.profiles.append(Profile(id: id, name: "Work", home: home.id))
            app.directory = fixture.make()
        }
        let record = WindowRecord(space: home.id)
        let first = windows.makeWindow(record: record)
        let next = windows.makeWindow(record: record)
        let other = windows.makeWindow(record: WindowRecord(space: Profile.personal.home))
        defer { first.closeAll(); next.closeAll(); other.closeAll() }

        XCTAssertTrue(first.prefs === other.prefs)
        XCTAssertTrue(first.bookmarks === next.bookmarks)
        XCTAssertFalse(first.bookmarks === other.bookmarks)
        XCTAssertTrue(first.history === next.history)
        XCTAssertFalse(first.history === other.history)
        XCTAssertFalse(first.typing === next.typing)
        XCTAssertTrue(first.signIn.passkeys as AnyObject === next.signIn.passkeys as AnyObject)
    }

    func testHistoryFollowsChangesOfStoreOwnershipIncludingNoOwner() {
        let local = Space(id: UUID(), name: "Local", colour: 2, sharesSignIns: false)
        let fixture = ProfileFixture([.first(), local])
        let directory = fixture.make()
        let stores = directory.dependencies(for: Space.firstID)
        let home = stores.mainHistory()
        let isolated = stores.history(local.id)
        let store = directory.store(for: local.id)
        XCTAssertFalse(home === isolated)
        XCTAssertTrue(stores.history(of: store) === isolated)
        directory.eraseSpace(local.id)
        XCTAssertTrue(stores.history(of: store) === home)
    }
}
