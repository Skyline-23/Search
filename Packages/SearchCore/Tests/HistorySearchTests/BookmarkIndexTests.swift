import Foundation
import HistorySearch
import XCTest

final class BookmarkIndexTests: XCTestCase {
    private func page(_ title: String, _ host: String) throws -> BookmarkIndex.Page {
        let url = try XCTUnwrap(URL(string: "https://" + host))
        return try XCTUnwrap(BookmarkIndex.Page(name: title, url: url))
    }

    func testAShorterTypoCanDisplaceALongerOneButATieKeepsTreeOrder() throws {
        let index = try BookmarkIndex(pages: [
            page("대한국민 news", "longest.example.test"),
            page("대한국민 one", "one.test"),
            page("대한국민 two", "two.test"),
            page("대한국민 three", "six.test"),
            page("대한국민 short", "s.test")
        ])
        let result = index.matches("대한민국", limit: 3)
        XCTAssertTrue(result.found.isEmpty)
        XCTAssertEqual(result.slips.map(\.name), ["대한국민 short", "대한국민 one", "대한국민 two"])
    }

    func testABetterRankStillWinsWhenAnAddressIsLonger() throws {
        let index = try BookmarkIndex(pages: [
            page("swfit", "a.test"),
            page("noswift", "bb.test"),
            page("read swift", "ccc.test"),
            page("irrelevant", "swift-longer.test"),
            page("short address", "swift.test"),
            page("same rank and length", "swift.more")
        ])
        let result = index.matches("swift", limit: 1)
        XCTAssertEqual(result.found.map(\.name), ["short address"])
        XCTAssertTrue(result.slips.isEmpty)
        let complete = index.matches("swift", limit: 6)
        XCTAssertEqual(complete.found.map(\.name), [
            "short address", "same rank and length", "irrelevant", "read swift", "noswift"
        ])
        XCTAssertEqual(complete.slips.map(\.name), ["swfit"])
    }

    func testCancellationStillReachesAPrunedSuffix() throws {
        let pages = try [page("swift", "swift.test")]
            + Array(repeating: page("no match", "longer-address.test"), count: 130)
        var calls = 0
        let result = BookmarkIndex(pages: pages).matches("swift", limit: 1) {
            calls += 1
            return calls > 1
        }
        XCTAssertTrue(result.found.isEmpty)
        XCTAssertTrue(result.slips.isEmpty)
        XCTAssertGreaterThan(calls, 1)
    }
}
