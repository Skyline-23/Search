import Foundation
import XCTest
@testable import Search

/// The tabs Search closed by itself (Archive.swift): newest first, a month
/// and five hundred at most, each profile's apart, and still there after
/// a relaunch.
@MainActor
final class ArchiveTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private let folder = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let writer = FileWriter(backups: nil)
    private lazy var journals = WindowJournals(backups: Backups(root: folder), writer: writer)

    override func tearDown() {
        writer.drain()
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func fresh() -> Archive {
        Archive(file: folder.appendingPathComponent(UUID().uuidString + ".json"), writer: writer)
    }

    private func site(_ i: Int) -> URL { URL(string: "https://site\(i).example/page")! }

    func testAddsNewestFirstAndMovesARepeatToTheTop() {
        let archive = fresh()
        let now = Date()
        archive.add(site(1), title: "One", at: now.addingTimeInterval(-60))
        archive.add(site(2), title: "Two", at: now.addingTimeInterval(-30))
        XCTAssertEqual(archive.tabs.map(\.title), ["Two", "One"])
        archive.add(site(1), title: "One again", at: now)
        XCTAssertEqual(archive.tabs.map(\.title), ["One again", "Two"], "one line per page")
    }

    func testKeepsNoMoreThanTheCapAndTheNewest() {
        let archive = fresh()
        let start = Date().addingTimeInterval(-3_600)
        for i in 0..<(Archive.cap + 40) {
            archive.add(site(i), title: "Tab \(i)", at: start.addingTimeInterval(Double(i)))
        }
        XCTAssertEqual(archive.tabs.count, Archive.cap)
        XCTAssertEqual(archive.tabs.first?.url, site(Archive.cap + 39))
        XCTAssertFalse(archive.tabs.contains { $0.url == site(39) }, "the oldest went")
        XCTAssertTrue(archive.tabs.contains { $0.url == site(40) })
    }

    func testAMonthOldTabGoes() {
        let archive = fresh()
        let now = Date()
        archive.add(site(1), title: "Old", at: now.addingTimeInterval(-Archive.lasts - 60))
        archive.add(site(2), title: "Recent", at: now.addingTimeInterval(-86_400))
        XCTAssertEqual(archive.tabs.map(\.title), ["Recent"], "past its month, it is not kept")
        // Not listed past its month even before anything else is added.
        XCTAssertEqual(archive.listed(now: now.addingTimeInterval(Archive.lasts)).count, 0)
    }

    func testListingExpiresOnlyTheTailEvenWithoutSearchWords() {
        let archive = fresh()
        let now = Date()
        archive.add(site(1), title: "Match", at: now)
        archive.add(site(2), title: "Match", at: now.addingTimeInterval(-1))
        archive.add(site(3), title: "New", at: now.addingTimeInterval(1))

        let later = now.addingTimeInterval(Archive.lasts)
        XCTAssertEqual(archive.listed(matching: "  ", now: later).map(\.url), [site(3), site(1)])
        XCTAssertEqual(archive.listed(matching: "match", now: later).map(\.url), [site(1)])
        XCTAssertEqual(archive.tabs.count, 3, "listing leaves the stored tabs alone")
    }

    func testSearchMatchesTitleAndAddress() {
        let archive = fresh()
        archive.add(URL(string: "https://docs.example/swift")!, title: "Swift Guide")
        archive.add(URL(string: "https://news.example/today")!, title: "Headlines")
        XCTAssertEqual(archive.listed(matching: "swift").map(\.title), ["Swift Guide"])
        XCTAssertEqual(archive.listed(matching: "NEWS today").map(\.title), ["Headlines"])
        XCTAssertEqual(archive.listed(matching: "nothing").count, 0)
        XCTAssertEqual(archive.listed().count, 2)
    }

    func testRemoveAndClear() {
        let archive = fresh()
        archive.add(site(1), title: "One")
        archive.add(site(2), title: "Two")
        archive.remove(archive.tabs[0].id)
        XCTAssertEqual(archive.tabs.map(\.title), ["One"])
        archive.clear()
        XCTAssertTrue(archive.tabs.isEmpty)
    }

    func testNoNameOrPasswordIsKept() {
        let archive = fresh()
        archive.add(URL(string: "https://me:secret@site.example/x")!, title: "Signed")
        XCTAssertEqual(archive.tabs.first?.url.absoluteString, "https://site.example/x")
    }

    func testSurvivesARelaunch() {
        let archive = fresh()
        let closed = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 600).rounded())
        archive.add(site(1), title: "One", at: closed.addingTimeInterval(-1))
        archive.add(site(2), title: "Two", at: closed)
        writer.drain()
        let again = Archive(file: archive.file, writer: writer)
        XCTAssertEqual(again.tabs, archive.tabs)
        XCTAssertEqual(again.tabs.first?.closed, closed)

        again.clear()
        writer.drain()
        XCTAssertTrue(Archive(file: archive.file, writer: writer).tabs.isEmpty)
    }

    func testReusingAProfileIDCannotShareOrReviveAnArchive() {
        let otherWriter = FileWriter(backups: nil)
        let other = WindowJournals(backups: Backups(root: folder.appendingPathComponent("other")), writer: otherWriter)
        let id = Profile.personalID
        let deleted = journals.archive(for: id)
        let kept = other.archive(for: id)
        XCTAssertFalse(deleted === kept)
        deleted.add(site(1), title: "First")
        kept.add(site(2), title: "Second")
        journals.forgetArchive(profile: id)
        deleted.add(site(3), title: "Late")
        writer.drain()
        otherWriter.drain()
        XCTAssertTrue(deleted.tabs.isEmpty)
        XCTAssertTrue(journals.archive(for: id).tabs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: deleted.file.path))
        XCTAssertEqual(kept.tabs.map(\.url), [site(2)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.file.path))
    }

    func testEachProfileKeepsItsOwn() {
        let mine = UUID(), theirs = UUID()
        defer {
            journals.forgetArchive(profile: mine)
            journals.forgetArchive(profile: theirs)
            writer.drain()
        }
        XCTAssertEqual(Archive.fileName(of: Profile.personalID), "archive.json")
        XCTAssertNotEqual(Archive.fileName(of: mine), Archive.fileName(of: theirs))
        XCTAssertTrue(journals.archive(for: mine) === journals.archive(for: mine), "one per profile")

        journals.archive(for: mine).add(site(1), title: "Mine")
        journals.archive(for: theirs).add(site(2), title: "Theirs")
        XCTAssertEqual(journals.archive(for: mine).tabs.map(\.title), ["Mine"])
        XCTAssertEqual(journals.archive(for: theirs).tabs.map(\.title), ["Theirs"])

        // Cleared in one, the other keeps its own.
        journals.archive(for: theirs).clear()
        XCTAssertEqual(journals.archive(for: mine).tabs.map(\.title), ["Mine"])

        // A profile deleted: its file gone, and nothing of it comes back.
        writer.drain()
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(Archive.fileName(of: mine)).path))
        journals.forgetArchive(profile: mine)
        writer.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(Archive.fileName(of: mine)).path))
        XCTAssertTrue(journals.archive(for: mine).tabs.isEmpty)
    }
}
