import BookmarkFormat
import CloudRecords
import Foundation
import SyncModels
import XCTest

final class BookmarkRecordTests: XCTestCase {
    private func json<T: Encodable>(_ value: T) -> Data { SyncRecord.encode(value)! }

    private func sites(_ range: ClosedRange<Int>) -> [BookmarkNode] {
        range.map { BookmarkNode(title: "Site \($0)", url: "https://example.test/\($0)") }
    }

    /// The same site or folder twice in a tree is not a tree that can't be
    /// read; a folder there twice holds what both did.
    func testTheSameBookmarkTwiceIsOne() throws {
        let one = sites(1...3), folder = BookmarkNode.folder("Folder", [one[0]])
        var again = folder
        again.children = [one[1]]
        let nested = BookmarkNode.folder("Outer", [again])
        let state = try BookmarkSync.read(["bookmarks": json([folder, one[2], nested, one[2]])])
        let merged = BookmarkSync.merge(base: [], local: [], remote: state, preferLocal: false)
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged[0].children, [one[0], one[1]])
    }

    func testWhatCountsAsAListThatDidntRead() {
        let mine = sites(1...10)
        XCTAssertTrue(BookmarkSync.wiped(mine, in: []))
        XCTAssertTrue(BookmarkSync.wiped(mine, in: Array(mine.prefix(5))))
        XCTAssertFalse(BookmarkSync.wiped(mine, in: Array(mine.prefix(6))))
        XCTAssertFalse(BookmarkSync.wiped(Array(mine.prefix(3)), in: [mine[0]]), "two are deletions")
        XCTAssertFalse(BookmarkSync.wiped([], in: mine))
        XCTAssertFalse(BookmarkSync.wiped(mine, in: [.folder("All", mine)]), "moved, not gone")
    }

    func testLateBookmarkAcknowledgementAndRestartKeepLocalAddition() throws {
        let a = BookmarkNode(title: "A", url: "https://a.test")
        let b = BookmarkNode(title: "B", url: "https://b.test")
        let c = BookmarkNode(title: "C", url: "https://c.test")
        var state = BookmarkSync(agreed: ["bookmarks": json([a])])
        state = try JSONDecoder().decode(BookmarkSync.self, from: json(state))
        let edit = BookmarkSync.Change(key: "bookmarks", data: json([a, c]), at: .now)
        let result = try state.receive([edit], local: [a, b], localDate: .distantPast)
        XCTAssertEqual(result, [a, c, b])
        XCTAssertEqual(try BookmarkSync.read(state.agreed), [a, c])
    }

    func testPublishingAChangePreservesFieldsFromAnotherDevice() throws {
        let node = try XCTUnwrap(sites(1...1).first)
        let previous = Data(#"[{"id":"\#(node.id.uuidString)","title":"Old","extra":{"value":3}}]"#.utf8)
        let publication = BookmarkPublication(roots: [node], records: ["bookmarks": previous])
        let parts = publication.parts()
        let joined = try XCTUnwrap(BookmarkFormat.joinBookmarks(parts))
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: joined) as? [[String: Any]])
        XCTAssertEqual(rows.first?["title"] as? String, node.title)
        XCTAssertEqual(rows.first?["extra"] as? [String: Int], ["value": 3])
        XCTAssertTrue(BookmarkPublication(roots: [node], records: ["bookmarks": joined]).parts().isEmpty)
    }

    func testIncompleteBatchKeepsAgreementAndIndependentCopies() throws {
        let original = sites(1...6)
        let record = ["bookmarks": json(original)]
        let first = BookmarkSync(agreed: record)
        var second = first
        let third = BookmarkSync.Change(key: "bookmarks.3", data: json([original[2]]), at: .now)
        XCTAssertThrowsError(try second.receive([third], local: original, localDate: .distantPast))
        XCTAssertEqual(second, first)
        second.saved("bookmarks", json([original[0]]), sending: record)
        XCTAssertEqual(first.agreed, record)
        XCTAssertNotEqual(first, second)
    }
}
