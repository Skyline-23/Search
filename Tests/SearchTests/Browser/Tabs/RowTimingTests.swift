import AppKit
import XCTest
@testable import Search

/// Read the same model values as a column layout. The first read after
/// assigning groups includes building its index. Repeats reuse a stable row.
@MainActor
final class RowTimingTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Sample: Encodable {
        let count, iteration, reads: Int
        let firstMs, repeatedMs: Double
    }

    func testRowTiming() throws {
        guard let path = ProcessInfo.processInfo.environment["SEARCH_ROW_SAMPLES"] else {
            throw XCTSkip("Local benchmark. Set SEARCH_ROW_SAMPLES to enable.")
        }
        _ = NSApplication.shared
        let window = testWindows.makeWindow(record: WindowRecord())
        defer { window.closeAll() }
        let prefs = window.prefs
        let saved = (prefs.usesTabGroups, prefs.sidebar, prefs.listsPins, prefs.splitView)
        defer { (prefs.usesTabGroups, prefs.sidebar, prefs.listsPins, prefs.splitView) = saved }
        prefs.usesTabGroups = false
        prefs.sidebar = true
        prefs.listsPins = true
        prefs.splitView = true

        var results = [Sample]()
        for count in [12, 118, 418] {
            while window.tabs.count < count { window.insert(Tab(services: testWindows.pageServices), at: window.tabs.count) }
            let row = window.tabs
            let group = TabGroup(id: UUID(), name: "Group", collapsed: false)
            window.tabGroups = [group]
            for (i, tab) in row.enumerated() {
                if i < 8 {
                    tab.pin = "P"
                    tab.listed = i >= 4
                } else if i.isMultiple(of: 2) {
                    tab.groupID = group.id
                }
            }
            func read() -> Int {
                window.pinnedCount + window.listedPins.count + window.squarePins.count
                    + window.tabs(in: group.id).count + window.tabs(in: nil).count
            }
            let reads = 128
            for iteration in 0..<16 {
                window.tabGroups = [group]
                let start = DispatchTime.now().uptimeNanoseconds
                let first = read()
                let next = DispatchTime.now().uptimeNanoseconds
                var sum = 0
                for _ in 0..<reads { sum += read() }
                let end = DispatchTime.now().uptimeNanoseconds
                XCTAssertEqual(first, count + 8)
                XCTAssertEqual(sum, reads * first)
                results.append(Sample(count: count, iteration: iteration, reads: reads,
                                      firstMs: Double(next - start) / 1e6, repeatedMs: Double(end - next) / 1e6))
            }
        }
        try JSONEncoder().encode(results).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
