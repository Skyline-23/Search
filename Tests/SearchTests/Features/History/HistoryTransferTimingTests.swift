import Foundation
import XCTest
@testable import Search

/// Optional comparison using saved pages with no credentials or live sites.
/// The gap includes scheduling, the worker, and applying the result. The
/// browser-import input is already decoded. The export includes the write.
@MainActor
final class HistoryTransferTimingTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Sample: Codable {
        let operation: String
        let iteration, pages: Int
        let elapsedMs, gapMs, cpuMs: Double
    }

    private func timed(_ name: String, round: Int, count: Int,
                       _ action: () async throws -> Void) async throws -> Sample {
        var last = DispatchTime.now().uptimeNanoseconds, longest = UInt64(0)
        let observer = Task { @MainActor in
            while !Task.isCancelled {
                let now = DispatchTime.now().uptimeNanoseconds
                longest = max(longest, now - last)
                last = now
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        defer { observer.cancel() }
        let cpu = clock()
        let start = DispatchTime.now().uptimeNanoseconds
        last = start
        try await action()
        let end = DispatchTime.now().uptimeNanoseconds
        let used = clock() - cpu
        longest = max(longest, end - last)
        observer.cancel()
        await observer.value
        return Sample(operation: name, iteration: round, pages: count,
                      elapsedMs: Double(end - start) / 1e6, gapMs: Double(longest) / 1e6,
                      cpuMs: Double(used) * 1000 / Double(CLOCKS_PER_SEC))
    }

    private func inputs(_ range: Range<Int>) -> [Chromium.Place] {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
        return range.map { index in
            let url = URL(string: "https://s\(index % 50).example/read/\(index)")!
            return Chromium.Place(url: url, title: "Saved page \(index)", count: index + 1,
                                  last: now.addingTimeInterval(Double(index)))
        }
    }

    private func fresh() -> History {
        let history = History(file: "timing-\(UUID()).json", read: { _ in nil })
        history.settleLoad()
        return history
    }

    private func measure(_ iteration: Int, importing places: [Chromium.Place]) async throws -> Sample {
        let history = fresh()
        defer { history.retire() }
        let importer = HistoryImport(worker: HistoryMergeWorker())
        let result = try await timed("import", round: iteration, count: places.count) {
            let accepted = await importer.apply(places, to: history)
            XCTAssertEqual(accepted, places.count)
        }
        let seen = history.everything()
        XCTAssertEqual(seen.first?.url, places.last?.url)
        // The most recent pages also have the highest counts. All older
        // pages must have been evicted in the same cap-and-slack batches.
        let dropped = max(0, (places.count - History.cap) / (History.slack + 1)) * (History.slack + 1)
        XCTAssertEqual(seen.map(\.url), places.dropFirst(dropped).reversed().map(\.url))
        XCTAssertEqual(seen.map(\.count), places.dropFirst(dropped).reversed().map(\.count))
        return result
    }

    func testTransferTiming() async throws {
        guard let path = ProcessInfo.processInfo.environment["SEARCH_TRANSFER_SAMPLES"] else {
            throw XCTSkip("Set SEARCH_TRANSFER_SAMPLES to measure history import and export")
        }
        let pages = inputs(0..<3_000)
        let stores = [fresh(), fresh(), fresh()]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("saved-\(UUID()).json")
        defer {
            stores.forEach { $0.retire() }
            try? FileManager.default.removeItem(at: file)
        }
        for (i, store) in stores.enumerated() {
            let start = i * 1_000
            for row in inputs(start..<(start + 2_000)) {
                store.take(row.url, title: row.title, count: row.count, last: row.last)
            }
        }
        let exports = FileExports()
        var samples = [Sample]()
        for round in -1..<6 {
            var repeated = [Sample]()
            for size in [100, 3_000] {
                repeated.append(try await measure(round, importing: Array(pages.prefix(size))))
            }
            repeated.append(try await timed("export", round: round, count: 6_000) {
                let message = await exports.save(.history(stores), to: file).value
                XCTAssertEqual(message, "\(4_000.formatted()) pages exported")
            })
            let decoded = try JSONDecoder().decode(HistoryExport.Document.self, from: Data(contentsOf: file))
            XCTAssertEqual(decoded.history.map(\.visitsCount), Array((1...4_000).reversed()))
            if round >= 0 { samples += repeated }
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
