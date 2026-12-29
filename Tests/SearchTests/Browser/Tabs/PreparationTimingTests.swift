import AppKit
import Darwin
import XCTest
@testable import Search

/// Only the cost of binding existing, unloaded tabs to a window. The
/// process allocation counters include unrelated activity during the call.
/// Use a fresh xctest process and compare medians across repetitions.
@MainActor
final class PreparationTimingTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Sample: Encodable {
        let tabs, iteration: Int
        let bytes, blocks: Int
        let firstMs, rebindMs: Double
    }

    private func measure(_ n: Int, _ iteration: Int, from first: Browser, to second: Browser) -> Sample {
        let tabs = (0..<n).map { _ in Tab(services: testWindows.pageServices, space: Space.firstID) }
        var start = malloc_statistics_t(), end = malloc_statistics_t()
        malloc_zone_statistics(nil, &start)
        let a = DispatchTime.now().uptimeNanoseconds
        for tab in tabs { first.prepare(tab) }
        let b = DispatchTime.now().uptimeNanoseconds
        malloc_zone_statistics(nil, &end)
        let c = DispatchTime.now().uptimeNanoseconds
        for tab in tabs { second.prepare(tab) }
        let d = DispatchTime.now().uptimeNanoseconds
        XCTAssertTrue(tabs.allSatisfy { $0.built == nil && $0.delegate === second })
        for tab in tabs { tab.close() }
        return Sample(tabs: n, iteration: iteration, bytes: Int(end.size_in_use) - Int(start.size_in_use),
                      blocks: Int(end.blocks_in_use) - Int(start.blocks_in_use),
                      firstMs: Double(b - a) / 1e6, rebindMs: Double(d - c) / 1e6)
    }

    func testPreparingTabs() async throws {
        guard let path = ProcessInfo.processInfo.environment["SEARCH_PREPARATION_SAMPLES"] else {
            throw XCTSkip("Local benchmark. Set SEARCH_PREPARATION_SAMPLES to enable.")
        }
        _ = NSApplication.shared
        let a = testWindows.makeWindow(record: WindowRecord()), b = testWindows.makeWindow(record: WindowRecord())
        defer { a.closeAll(); b.closeAll() }
        var samples = [Sample]()
        for count in [12, 118, 418] {
            for iteration in 0..<10 {
                await Task.yield()
                let sample = autoreleasepool { measure(count, iteration, from: a, to: b) }
                samples.append(sample)
            }
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
