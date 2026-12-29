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

    override func setUp() {
        _ = NSApplication.shared
    }

    func testIndependentApplicationsDoNotConsumeEachOthersFirstWindow() {
        let window = Browser(record: WindowRecord())
        defer { window.closeAll() }
        var starts = [String]()
        let one = AppDependencies.FirstWindow()
        let two = AppDependencies.FirstWindow()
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
        let profile = Profiles.shared.add(named: "DI tests")
        defer { Profiles.shared.delete(profile.id) }
        let record = WindowRecord(space: profile.home)
        let first = Browser(record: record)
        let next = Browser(record: record)
        let other = Browser(record: WindowRecord(space: Profile.personal.home))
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
        let profile = Profile.personalID
        let home = History(file: "di-\(UUID()).json")
        let isolated = History(file: "di-\(UUID()).json")
        let store = WKWebsiteDataStore.nonPersistent()
        var owner: UUID? = UUID()
        let stores = ProfileDependencies(id: profile, profiles: .shared, bookmarks: Profiles.bookmarks(profile),
                                         spaces: { [] }, mainHistory: { home }, histories: { [home, isolated] },
                                         history: { _ in isolated },
                                         owner: { _ in owner })
        XCTAssertTrue(stores.history(of: store) === isolated)
        owner = nil
        XCTAssertTrue(stores.history(of: store) === home)
    }
}
