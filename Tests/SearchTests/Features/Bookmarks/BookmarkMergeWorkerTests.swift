import BookmarkFormat
import Combine
import TransientPreferences
import XCTest
@testable import Search

@MainActor
final class BookmarkMergeWorkerTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private actor DuringMerge: BookmarkMerging {
        private let checkpoint: PreparationCheckpoint
        private let worker = BookmarkMergeWorker()
        private(set) var runs = 0

        init(_ checkpoint: PreparationCheckpoint) { self.checkpoint = checkpoint }

        func merge(roots: [Bookmark], incoming: [Bookmark], from name: String, top: String?,
                   replacing: [UUID], control: ImportFile.Control?) async throws -> BookmarkMerge {
            let result = try await worker.merge(roots: roots, incoming: incoming, from: name, top: top,
                                                replacing: replacing, control: control)
            runs += 1
            await checkpoint.reach()
            return result
        }
    }

    func testSourceChangedDuringReadIsRevalidatedBeforeWithdrawal() async throws {
        let a = Bookmark.site("One", URL(string: "https://first.example/")!)
        let b = Bookmark.site("Two", URL(string: "https://second.example/")!)
        let records = ImportRecords(store: MemoryDefaults())
        let name = "Source"
        records.note(name, bookmarks: [a.id], bookmarks: 1)
        let checkpoint = PreparationCheckpoint()
        let subscription = checkpoint.first.sink {
            records.note(name, bookmarks: [b.id], bookmarks: 1, replacing: true)
        }
        defer { subscription.cancel() }
        let worker = DuringMerge(checkpoint)
        let list = isolatedLibrary().bookmarks(prepare: worker)
        defer { list.retire() }
        list.adopt([a, b])
        let outcome = try await list.takeNoting([], from: name) { records.of(name)?.bookmarkIDs ?? [] }
        let runs = await worker.runs
        XCTAssertEqual(runs, 2)
        XCTAssertEqual(outcome.added, 0)
        XCTAssertEqual(list.roots, [a])
        XCTAssertTrue(list.contains(a.address!))
        XCTAssertFalse(list.contains(b.address!))
    }

    func testRetiringAProfileDiscardsPreparedChangesAndCancelsItsFile() async throws {
        @MainActor final class Holder { weak var store: Bookmarks? }
        let holder = Holder()
        let checkpoint = PreparationCheckpoint()
        let subscription = checkpoint.first.sink { holder.store?.retire() }
        defer { subscription.cancel() }
        let worker = DuringMerge(checkpoint)
        let list = isolatedLibrary().bookmarks(prepare: worker)
        holder.store = list
        let file = ImportFile.Control()
        let mark = Bookmark.site("Site", URL(string: "https://site.example")!)
        do {
            _ = try await list.takeFile([mark], from: "Source", control: file)
            XCTFail("An import into a removed profile must stop")
        } catch is CancellationError {}
        XCTAssertTrue(file.isCancelled)
        XCTAssertTrue(list.roots.isEmpty)
    }

    func testTopLevelAndSourceRecordsUseTheSuppliedDomain() async throws {
        let a = MemoryDefaults(), b = MemoryDefaults()
        let left = isolatedLibrary(settings: a).bookmarks()
        let right = isolatedLibrary(settings: b).bookmarks()
        defer { left.retire(); right.retire() }
        let mark = Bookmark.site("First", URL(string: "https://first.example/")!)
        let data = try await left.takeNoting([mark], from: "Desk")
        ImportRecords(store: a).note("Desk", bookmarks: data.ids, bookmarks: data.added)
        let other = Bookmark.site("Second", URL(string: "https://second.example/")!)
        _ = try await right.takeNoting([other], from: "Elsewhere")
        XCTAssertEqual(a.string(forKey: "bookmarks.top"), "Desk")
        XCTAssertEqual(b.string(forKey: "bookmarks.top"), "Elsewhere")
        XCTAssertNil(ImportRecords(store: b).of("Desk"))
        XCTAssertEqual(ImportRecords(store: a).of("Desk")?.bookmarkIDs, [mark.id])
    }
}
