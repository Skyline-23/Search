import Foundation
import HistorySearch
import XCTest

final class HistoryLedgerTests: XCTestCase {
    private enum Display: HistoryAddress {
        static func editable(_ url: URL) -> String { (url.host() ?? "") + url.path() }
    }

    private func ledger() -> HistoryLedger {
        HistoryLedger(display: Display.self)
    }

    func testQueriesHoldAnIndependentValueWhileAReplacementIsPrepared() throws {
        let time = Date()
        let doc = try XCTUnwrap(URL(string: "https://docs.example/intro"))
        var before = ledger()
        before.record(doc, title: "Read", at: time)
        let query = before.index(knownSites: [])
        let key = try XCTUnwrap(before.visits.first { $0.value.title == "Read" }?.key)
        var next = before
        next.retitle(key, to: "Updated")
        XCTAssertEqual(before.visits[key]?.title, "Read")
        XCTAssertEqual(next.visits[key]?.title, "Updated")
        next.remove(Set(next.visits.keys))
        XCTAssertTrue(next.pageText.isEmpty)
        XCTAssertTrue(next.weights.isEmpty)
        XCTAssertTrue(next.visitedHosts.isEmpty)
        XCTAssertFalse(query.suggestions(for: "docs").isEmpty)
        XCTAssertTrue(next.index(knownSites: []).suggestions(for: "docs").isEmpty)
        XCTAssertEqual(before.visits.count, 2, "a deep page also credits its home")
    }

    func testImportedCountsTakeTheMaximumAndRestoringAnOldArchiveCombinesAliases() throws {
        var book = ledger()
        let now = Date()
        let url = try XCTUnwrap(URL(string: "https://site.example/notes"))
        book.take(url, title: "A", count: 4, last: now)
        book.take(url, title: "B", count: 3, last: now.addingTimeInterval(1))
        XCTAssertEqual(book.visits.values.first?.count, 4)
        XCTAssertEqual(book.visits.values.first?.title, "A")
        let old = Visit(url: "https://u:secret@site.example/notes/", key: "legacy", title: "Old",
                        count: 2, last: now.addingTimeInterval(-1))
        let current = try XCTUnwrap(book.visits.values.first)
        XCTAssertTrue(book.restore([current, old]))
        XCTAssertEqual(book.visits.count, 1)
        XCTAssertEqual(book.visits.values.first?.count, 6)
        XCTAssertEqual(book.visits.values.first?.title, "A")
        XCTAssertFalse(book.visits.values.contains { $0.url.contains("secret") })
    }

    func testLatestPagesSurviveTheCutAndDroppedHostsLoseTheirPrefixes() throws {
        var book = ledger()
        let cutoff = HistoryLedger.cap + HistoryLedger.slack
        let now = Date()
        for n in 0...cutoff {
            let url = try XCTUnwrap(URL(string: "https://s\(n).example/page"))
            book.take(url, title: "Page", count: n == cutoff ? 1 : 10,
                      last: now.addingTimeInterval(Double(n - cutoff)))
        }
        XCTAssertEqual(book.visits.count, HistoryLedger.cap)
        XCTAssertTrue(book.visitedHosts.contains("s\(cutoff).example"))
        XCTAssertEqual(Set(book.visits.keys), Set(book.pageText.keys))
        XCTAssertEqual(book.visitedHosts, Set(book.pageText.values.map(\.host)))
        XCTAssertEqual(Set(book.weights.keys), Set(book.pageText.values.flatMap(\.trail)))
    }
}
