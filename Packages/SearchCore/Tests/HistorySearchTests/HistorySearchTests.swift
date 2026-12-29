import Foundation
import HistorySearch
import XCTest

final class HistorySearchTests: XCTestCase {
    let epoch = Date(timeIntervalSince1970: 1_000)

    func testFrozenRankingAndHostCountsIncludeOnlyTheRightPaths() throws {
        let keys = ["docs.test", "docs.test/api", "docs.test/apis", "other.docs.test/api", "notdocs.test/api"]
        var visits = [String: Visit]()
        var pages = [String: PageText]()
        for (offset, key) in keys.enumerated() {
            let url = try XCTUnwrap(URL(string: "https://" + key))
            visits[key] = Visit(url: url.absoluteString, key: key, title: "Manual", count: offset + 1, last: epoch)
            pages[key] = PageText(address: key, host: try XCTUnwrap(url.host()), homepage: offset == 0, title: "Manual")
        }
        let index = HistoryIndex(visits: visits, pageText: pages, weights: ["docs.test/api": 100],
                                 visitedHosts: ["docs.test"], epoch: epoch,
                                 knownSites: [.init(host: "docs.test", title: "Hidden")])
        visits.removeAll()
        XCTAssertEqual(index.visits(to: ["docs.test", "docs.test/api"]), ["docs.test": 10, "docs.test/api": 2])
        let result = index.suggestions(for: "docs", limit: 3, now: epoch)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.first?.key, "docs.test/api")
        XCTAssertTrue(result.allSatisfy { $0.kind == .visited })
        XCTAssertTrue(index.suggestions(for: "docs", limit: 0).isEmpty)
        XCTAssertTrue(index.suggestions(for: "docs", cancelled: { true }).isEmpty)
    }

    func testMultiByteTranspositionOnlyFillsRemainingSlots() throws {
        let exact = try XCTUnwrap(BookmarkIndex.Page(name: "대한국민 뉴스", url: XCTUnwrap(URL(string: "https://a.test"))))
        let close = try XCTUnwrap(BookmarkIndex.Page(name: "대한민국 자료", url: XCTUnwrap(URL(string: "https://b.test"))))
        let first = BookmarkIndex(pages: [close, exact]).matches("대한국민", limit: 1)
        XCTAssertEqual(first.found.map(\.name), [exact.name])
        XCTAssertTrue(first.slips.isEmpty)
        let both = BookmarkIndex(pages: [exact, close]).matches("대한국민", limit: 2)
        XCTAssertEqual(both.slips.map(\.name), [close.name])
        XCTAssertNil(BookmarkIndex.Page(name: "script", url: try XCTUnwrap(URL(string: "javascript:void(0)"))))
    }

    func testRoundTripVisitWireKeys() throws {
        let fixture = Data(#"{"url":"https://a.test","key":"a.test","title":"a","count":7,"last":200}"#.utf8)
        let visit = try JSONDecoder().decode(Visit.self, from: fixture)
        let encoded = try JSONEncoder().encode(visit)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: encoded) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: fixture) as? NSDictionary)
    }
}
