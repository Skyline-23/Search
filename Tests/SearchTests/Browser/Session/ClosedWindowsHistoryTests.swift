import Foundation
import XCTest
@testable import Search

/// A window closed while another stayed open: kept past the run that closed
/// it, so History can show "Multiple Tabs (N)" and bring it back — as its
/// own window, its tabs (pins included, pinned, never duplicated).
@MainActor
final class ClosedWindowsHistoryTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func row(_ urls: [String], pinned: [String] = []) -> Session.Shape {
        let tabs = urls.map { url in
            Session.Entry(url: url, title: url, pin: pinned.contains(url) ? "p" : nil)
        }
        return Session.Shape(tabs: tabs, active: 0)
    }

    private func record(space: UUID = Space.firstID, _ shape: Session.Shape) -> WindowRecord {
        var record = WindowRecord(space: space)
        record.rows[space.uuidString] = shape
        return record
    }

    func testASecondRootDoesNotShareTheClosedWindowCacheOrEraseTheFirst() {
        let profile = Profile.personalID
        let other = isolatedWindows()
        let item = record(row(["https://kept.example"]))
        let journal = testWindows.journals.closed
        journal.remember(item, profileID: profile)
        XCTAssertTrue(other.journals.closed.all(profileID: profile).isEmpty)
        other.journals.closed.forget(profileID: profile)
        XCTAssertEqual(journal.all(profileID: profile).first?.id, item.id)
        let reopened = ClosedWindows(file: testFolder.appendingPathComponent("closed-windows.json"),
                                     writer: FileWriter(backups: nil))
        XCTAssertEqual(reopened.all(profileID: profile).first?.id, item.id)
    }

    func testInteractionStateSurvivesInMemoryButNeverEntersTheJournal() throws {
        let state = NSObject()
        var shape = row(["https://kept.example"])
        shape.tabs[0].keepsake = Browser.Keepsake(state: state)
        XCTAssertEqual(shape.tabs[0].keepsake, Browser.Keepsake(state: state))
        XCTAssertNotEqual(shape.tabs[0].keepsake, Browser.Keepsake(state: NSObject()))

        let id = UUID()
        let journal = testWindows.journals.closed
        journal.remember(record(shape), profileID: id)
        let key = Space.firstID.uuidString
        let tab = try XCTUnwrap(journal.all(profileID: id).first?.record.rows[key]?.tabs.first)
        XCTAssertTrue(tab.keepsake?.state === state)

        let reopened = ClosedWindows(file: testFolder.appendingPathComponent("closed-windows.json"),
                                     writer: FileWriter(backups: nil))
        let saved = try XCTUnwrap(reopened.all(profileID: id).first?.record.rows[key]?.tabs.first)
        XCTAssertEqual(saved.url, tab.url)
        XCTAssertNil(saved.keepsake)
    }

    func testRememberingSkipsAnEmptyWindow() {
        let profile = UUID()
        testWindows.journals.closed.remember(record(row([])), profileID: profile)
        XCTAssertTrue(testWindows.journals.closed.all(profileID: profile).isEmpty, "nothing to bring back for a window with no tabs")
    }

    func testClosedWindowCountsEveryTab() {
        let profile = UUID()
        testWindows.journals.closed.remember(record(row(["https://a.example", "https://b.example"], pinned: ["https://a.example"])), profileID: profile)
        let entries = testWindows.journals.closed.all(profileID: profile)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.tabCount, 2, "pinned and ordinary tabs both count toward Multiple Tabs (N)")
    }

    func testEntriesAreKeptSeparateByProfile() {
        let mine = UUID()
        let someoneElses = UUID()
        testWindows.journals.closed.remember(record(row(["https://mine.example"])), profileID: mine)
        testWindows.journals.closed.remember(record(row(["https://theirs.example"])), profileID: someoneElses)
        XCTAssertEqual(testWindows.journals.closed.all(profileID: mine).map(\.record.rows[Space.firstID.uuidString]?.tabs.first?.url), ["https://mine.example"])
        XCTAssertEqual(testWindows.journals.closed.all(profileID: someoneElses).map(\.record.rows[Space.firstID.uuidString]?.tabs.first?.url), ["https://theirs.example"])
    }

    func testNewestFirst() {
        let profile = UUID()
        testWindows.journals.closed.remember(record(row(["https://first.example"])), profileID: profile)
        testWindows.journals.closed.remember(record(row(["https://second.example"])), profileID: profile)
        let entries = testWindows.journals.closed.all(profileID: profile)
        XCTAssertEqual(entries.map(\.tabCount), [1, 1])
        XCTAssertGreaterThanOrEqual(entries[0].closedAt.timeIntervalSince1970, entries[1].closedAt.timeIntervalSince1970)
    }

    /// The store side of restoring, with no window opened (`restore(_:)`
    /// itself is `take(_:)` plus `Browser(record:)` — see
    /// testRestoredWindowKeepsPinsAsPinsNotAsDuplicateTabs for that part).
    func testTakingAnEntryRemovesItFromHistory() {
        let profile = UUID()
        testWindows.journals.closed.remember(record(row(["https://once.example"])), profileID: profile)
        guard let id = testWindows.journals.closed.all(profileID: profile).first?.id else {
            return XCTFail("expected a closed window to take")
        }
        let taken = testWindows.journals.closed.take(id)
        XCTAssertEqual(taken?.id, id)
        XCTAssertTrue(testWindows.journals.closed.all(profileID: profile).isEmpty,
                      "taken once: not offered again by both History and ⇧⌘T")
        XCTAssertNil(testWindows.journals.closed.take(id), "a second take finds nothing left to take")
    }

    func testClearingHistoryForgetsClosedWindowsOfItsSpaces() {
        let profile = UUID()
        let space = UUID()
        testWindows.journals.closed.remember(record(space: space, row(["https://cleared.example"])), profileID: profile)
        testWindows.journals.closed.remember(record(row(["https://elsewhere.example"])), profileID: profile)
        testWindows.journals.closed.forgetClosed(spaces: [space], since: nil)
        let left = testWindows.journals.closed.all(profileID: profile)
        XCTAssertEqual(left.map(\.record.space), [Space.firstID], "only the cleared space's closed window goes")
    }

    func testClearingATimeRangeLeavesOlderClosedWindows() {
        let profile = UUID()
        var old = record(row(["https://old.example"]))
        old.id = UUID()
        testWindows.journals.closed.remember(old, profileID: profile)
        Thread.sleep(forTimeInterval: 0.02)
        let cutoff = Date()
        Thread.sleep(forTimeInterval: 0.02)
        var recent = record(row(["https://recent.example"]))
        recent.id = UUID()
        testWindows.journals.closed.remember(recent, profileID: profile)
        testWindows.journals.closed.forgetClosed(spaces: [Space.firstID], since: cutoff)
        let left = testWindows.journals.closed.all(profileID: profile)
        XCTAssertEqual(left.count, 1)
        XCTAssertEqual(left.first?.record.rows[Space.firstID.uuidString]?.tabs.first?.url, "https://old.example")
    }

    /// Restoring goes through Browser(record:) — the same path a relaunch
    /// already uses — so a pinned tab comes back pinned, not as a second,
    /// ordinary tab beside it.
    func testRestoredWindowKeepsPinsAsPinsNotAsDuplicateTabs() {
        // The space's pins are authoritative. Only the first window in a
        // fresh store seeds them from its session. Other tests may already
        // have opened a window and loaded the shared definitions.
        let profile = testWindows.directory.profiles.add(named: "Window restore")
        defer { testWindows.directory.profiles.delete(profile.id) }
        let pin = PinDef(id: UUID(), letter: "p", home: "https://pinned.example", title: "Pinned", name: nil)
        testWindows.pins.adopt([profile.home: [pin]], in: [profile.home], shared: [], profile: profile.id)
        let shape = row([pin.home, "https://ordinary.example"], pinned: [pin.home])
        testWindows.journals.closed.remember(record(space: profile.home, shape), profileID: profile.id)
        guard let entry = testWindows.journals.closed.all(profileID: profile.id).first else {
            return XCTFail("expected a closed window to restore")
        }
        let restored = testWindows.makeWindow(record: entry.record)
        defer { restored.closeAll() }
        XCTAssertEqual(restored.tabs.filter { $0.address?.absoluteString == "https://ordinary.example" }.count, 1)
        XCTAssertEqual(restored.tabs.first { $0.address?.absoluteString == pin.home }?.pinID, pin.id)
        XCTAssertEqual(restored.tabs.filter { $0.address?.absoluteString == "https://pinned.example" }.count, 1,
                        "the pinned tab comes back once, pinned — not again as a plain tab")
        XCTAssertEqual(restored.tabs.first { $0.address?.absoluteString == "https://pinned.example" }?.pin, "p")
    }
}
