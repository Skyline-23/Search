import Foundation
import XCTest
import BookmarkFormat

final class BookmarkFormatTests: XCTestCase {
    func testOneRecordPreservesTheOriginalBytes() {
        let data = Data(#"[{ "id": "folder", "children": [] }]"#.utf8)
        XCTAssertEqual(BookmarkFormat.splitBookmarks(data, budget: data.count), [data])
        XCTAssertEqual(BookmarkFormat.joinBookmarks([data]), data)
    }

    func testContinuedFoldersKeepOrderAndUnknownFields() throws {
        let children = (0..<60).map { ["id": String($0), "url": "https://example.test/\($0)", "extra": "keep"] }
        let inner: [String: Any] = ["id": "inner", "children": children]
        let outer: [String: Any] = ["id": "outer", "children": [inner], "future": true]
        let data = try JSONSerialization.data(withJSONObject: [outer], options: [.sortedKeys, .withoutEscapingSlashes])
        let parts = BookmarkFormat.splitBookmarks(data, budget: 384)
        XCTAssertGreaterThan(parts.count, 10)
        let records = Dictionary(uniqueKeysWithValues: parts.enumerated().map {
            (BookmarkFormat.bookmarksKey($0.offset + 1), $0.element)
        })
        let sorted = BookmarkFormat.bookmarksParts(in: records)
        XCTAssertEqual(sorted.map(\.data), parts)
        XCTAssertEqual(BookmarkFormat.joinBookmarks(parts), data)
    }

    func testRejectsMalformedPartsAndIgnoresUnrelatedKeys() {
        XCTAssertNil(BookmarkFormat.joinBookmarks([Data("[]".utf8), Data("{".utf8)]))
        XCTAssertNil(BookmarkFormat.bookmarksPart("pins"))
        XCTAssertNil(BookmarkFormat.bookmarksPart("bookmarks.1"))
        XCTAssertEqual(BookmarkFormat.bookmarksPart("bookmarks"), 1)
    }
}
