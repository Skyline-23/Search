import AppKit
import XCTest
@testable import Search

@MainActor
final class WindowScopeTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() { _ = NSApplication.shared }

    func testChildWindowsInheritProvidersAndDefaultsWithoutSharingInputOrOffers() throws {
        let suite = "windows-\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let signIn = AppDependencies.live.signIn()
        var starts = 0
        var configuration = AppDependencies.live
        configuration.defaults = store
        configuration.signIn = { signIn }
        configuration.launch = .init { _ in starts += 1 }
        let windows = Browsers { configuration }
        let parent = windows.makeWindow(record: WindowRecord())
        let popup = parent.windows.makeWindow(record: WindowRecord(space: parent.spaceID), websitePopup: true)
        let other = parent.windows.makeWindow(record: WindowRecord(space: parent.spaceID), privateWindow: true)
        defer { parent.closeAll(); popup.closeAll(); other.closeAll() }

        XCTAssertEqual(starts, 1)
        XCTAssertTrue(popup.websitePopup)
        XCTAssertTrue(other.privateWindow)
        for child in [popup, other] {
            XCTAssertTrue(child.windows === windows)
            XCTAssertTrue(child.signIn.apple === signIn.apple)
            XCTAssertTrue(child.credentials.appleOffer.store === store)
            XCTAssertFalse(child.credentials === parent.credentials)
            XCTAssertFalse(child.typing === parent.typing)
            XCTAssertFalse(child.findSession === parent.findSession)
            XCTAssertFalse(child.prompts === parent.prompts)
        }
        parent.typing.typed = "only here"
        XCTAssertTrue(popup.typing.typed.isEmpty)
        XCTAssertTrue(other.typing.typed.isEmpty)
    }

    func testTwoRegistriesDoNotShareTheFrontWindowOrTheListOfOwners() {
        var configuration = AppDependencies.live
        configuration.launch = .init { _ in }
        let one = Browsers { configuration }
        let two = Browsers { configuration }
        let first = one.makeWindow(record: WindowRecord(), websitePopup: true)
        let second = two.makeWindow(record: WindowRecord(), websitePopup: true)
        one.register(first)
        two.register(second)
        XCTAssertEqual(one.all.count, 1)
        XCTAssertEqual(two.all.count, 1)
        XCTAssertTrue(one.front === first)
        XCTAssertTrue(two.front === second)
        one.discard(first)
        XCTAssertTrue(one.all.isEmpty)
        XCTAssertNil(one.front)
        XCTAssertTrue(two.front === second)
        two.discard(second)
        XCTAssertTrue(two.all.isEmpty)
    }

    func testFirstWindowReadsTheJournalOnlyOnceAndNewWindowsDoNotReadIt() {
        var reads = 0
        var opening = WindowRecord()
        opening.folded = true
        opening.pinless = true
        let journal = WindowRecords(read: {
            reads += 1
            return [opening]
        }, write: { _, _ in })
        var configuration = AppDependencies.live
        configuration.launch = .init { _ in }
        let windows = Browsers(records: journal) { configuration }
        let first = windows.makeWindow(record: nil)
        defer { first.closeAll() }
        XCTAssertTrue(first.folded)
        XCTAssertTrue(first.pinless)
        XCTAssertEqual(reads, 1)
        let another = windows.makeWindow(record: WindowRecord())
        defer { another.closeAll() }
        XCTAssertFalse(another.pinless)
        XCTAssertEqual(reads, 1)
    }
}
