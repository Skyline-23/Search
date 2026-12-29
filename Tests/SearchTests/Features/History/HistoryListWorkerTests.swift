import Foundation
import XCTest
@testable import Search

@MainActor
final class HistoryListWorkerTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func store() -> History {
        let store = History(file: "history-list-\(UUID().uuidString).json")
        store.settleLoad()
        return store
    }

    func testFilteringMatchesHistoryAndKeepsTheRightDayBoundaries() async throws {
        let history = store()
        defer { history.retire() }
        let list = HistoryListWorker()
        for i in 0..<16 {
            let url = try XCTUnwrap(URL(string: "https://example.test/story/\(i)"))
            history.record(url, title: i % 2 == 0 ? "한글 \(i)" : "Résumé \(i)",
                           at: Date(timeIntervalSince1970: Double(i * 21_600)))
        }
        for query in ["", "한글", " RÉSUMÉ ", "story/1", "missing"] {
            let result = await list.page(history.listSnapshot(), matching: query)
            let page = try XCTUnwrap(result)
            XCTAssertEqual(page.traces, history.everything(matching: query))
            var visible: [History.Trace] = []
            for (i, line) in page.lines.enumerated() {
                if case .trace(let trace, let first, let last) = line.kind {
                    visible.append(trace)
                    XCTAssertGreaterThan(i, 0)
                    if i > 0, case .day = page.lines[i - 1].kind { XCTAssertTrue(first) }
                    else { XCTAssertFalse(first) }
                    if i + 1 < page.lines.count, case .trace = page.lines[i + 1].kind { XCTAssertFalse(last) }
                    else { XCTAssertTrue(last) }
                }
            }
            XCTAssertEqual(visible, page.traces)
        }
    }

    func testEqualRevisionNumbersInDifferentStoresDoNotShareRows() async throws {
        let first = store(), second = store()
        defer { first.retire(); second.retire() }
        let list = HistoryListWorker()
        for (n, history) in [first, second].enumerated() {
            history.record(try XCTUnwrap(URL(string: "https://site\(n).test/post")), title: "Post")
            let result = await list.page(history.listSnapshot(), matching: "")
            XCTAssertEqual(result?.traces, history.everything())
        }
        let before = second.listSnapshot()
        second.forget()
        XCTAssertNotEqual(before.version, second.listVersion)
        let empty = await list.page(second.listSnapshot(), matching: "")
        XCTAssertEqual(empty?.traces, [])
        let original = await list.page(first.listSnapshot(), matching: "")
        XCTAssertEqual(original?.traces.count, 1)
    }
}
