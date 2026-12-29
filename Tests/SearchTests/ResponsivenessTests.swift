import Foundation
import XCTest
@testable import Search

/// Use identical trees in the preparation and publication probes.
func benchmarkBookmarks(pageCount: Int) throws -> [Bookmark] {
    precondition(pageCount.isMultiple(of: 40))
    return try (0..<40).map { folder in
        let pages = try (0..<(pageCount / 40)).map { i in
            let url = try XCTUnwrap(URL(string: "https://example.test/articles/reading-list/\(folder)/\(i)?view=expanded"))
            return Bookmark.site("A page in a reading list \(folder)-\(i)", url)
        }
        return Bookmark.folder("Folder \(folder)", pages)
    }
}

/// A queued main-actor job measures availability independently of the time
/// the caller waits for its result. Run with a release build. No CloudKit,
/// user profile or network is involved.
@MainActor
final class ResponsivenessTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Sample: Encodable {
        let workload: String
        let variant: String
        let elapsedMs: Double
        let mainWaitMs: Double
    }

    private var samples: [Sample] = []

    private func measure<Value>(_ workload: String, _ variant: String,
                                _ operation: @MainActor () async -> Value) async -> Value {
        let start = DispatchTime.now().uptimeNanoseconds
        let probe = Task { @MainActor in DispatchTime.now().uptimeNanoseconds }
        let result = await operation()
        let end = DispatchTime.now().uptimeNanoseconds
        let began = await probe.value
        samples.append(Sample(workload: workload, variant: variant,
                              elapsedMs: Double(end - start) / 1e6, mainWaitMs: Double(began - start) / 1e6))
        return result
    }

    func testBackgroundWork() async throws {
        let output = ProcessInfo.processInfo.environment["SEARCH_RESPONSIVENESS_OUT"]
        try XCTSkipIf(output == nil, "Set SEARCH_RESPONSIVENESS_OUT to a JSON file to run the benchmark")
        let worker = BookmarkWorker()
        for count in [400, 6000] {
            let children = try benchmarkBookmarks(pageCount: count)
            let input = BookmarkPublication(roots: children, records: [:])
            let expected = input.parts()
            XCTAssertEqual(expected.count > 1, count == 6000)
            for i in 0..<12 {
                for direct in [i.isMultiple(of: 2), !i.isMultiple(of: 2)] {
                    let bytes = await measure("bookmarks-\(count)", direct ? "main" : "worker") {
                        if direct { return input.parts() }
                        return await worker.prepare(input)
                    }
                    XCTAssertEqual(bytes, expected)
                }
            }
        }

        let history = History(file: "history-bench-\(UUID().uuidString).json")
        defer { history.retire() }
        history.settleLoad()
        for i in 0..<2000 {
            history.take(try XCTUnwrap(URL(string: "https://site\(i % 30).test/news/\(i)")),
                         title: i % 10 == 0 ? "한글 기사" : "Reading list", count: 1,
                         last: Date(timeIntervalSince1970: Double(i * 1800)))
        }
        for round in 0..<12 {
            let list = HistoryListWorker()
            for (name, query) in [("open", ""), ("broad", "news"), ("title", "한글")] {
                let expected = history.everything(matching: query)
                for direct in [round.isMultiple(of: 2), !round.isMultiple(of: 2)] {
                    let rows = await measure("history-" + name, direct ? "main" : "worker") {
                        if direct {
                            let traces = history.everything(matching: query)
                            let calendar = Calendar.current
                            let days = Dictionary(grouping: traces) { calendar.startOfDay(for: $0.last) }
                            return days.keys.sorted(by: >).flatMap { day in
                                (days[day] ?? []).sorted { $0.last > $1.last }
                            }
                        }
                        return await list.page(history.listSnapshot(), matching: query)?.traces ?? []
                    }
                    XCTAssertEqual(rows, expected)
                }
            }
        }
        let file = URL(fileURLWithPath: try XCTUnwrap(output))
        try JSONEncoder().encode(samples).write(to: file, options: .atomic)
    }
}
