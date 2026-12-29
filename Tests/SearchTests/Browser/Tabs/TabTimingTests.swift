import AppKit
import XCTest
@testable import Search

/// Set SEARCH_TAB_SAMPLES to a file to measure the model phase of tab
/// selection. No pages are loaded, no view hierarchy is rendered.
@MainActor
final class TabTimingTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Sample: Encodable {
        let visible, parked, step, iteration, switches: Int
        let elapsedMs, cpuMs: Double
    }

    private func run(visible: Int, parked: Int) async throws -> [Sample] {
        _ = NSApplication.shared
        let window = testWindows.makeWindow(record: WindowRecord())
        defer { window.closeAll() }
        let prefs = window.prefs
        let saved = (prefs.usesTabGroups, prefs.splitView)
        defer { (prefs.usesTabGroups, prefs.splitView) = saved }
        prefs.usesTabGroups = true
        prefs.splitView = true
        while window.tabs.count < visible { window.insert(Tab(services: testWindows.pageServices), at: window.tabs.count) }
        let row = window.tabs
        XCTAssertEqual(row.count, visible)
        if parked > 0 {
            window.parked[UUID()] = Parked(tabs: (0..<parked).map { _ in Tab(services: testWindows.pageServices) }, active: nil)
        }
        window.activeID = row[0].id
        var output: [Sample] = []
        for step in [1, 17] {
            // Include short hops between the same two tabs, then walks
            // through distinct tabs with a growing switcher history.
            let plan = (1...128).map { row[step == 1 ? $0 % 2 : ($0 * step) % row.count].id }
            for iteration in 0..<16 {
                await Task.yield()
                let cpu = clock()
                let start = DispatchTime.now().uptimeNanoseconds
                for id in plan { window.activeID = id }
                let end = DispatchTime.now().uptimeNanoseconds
                let cpuMS = Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC)
                XCTAssertEqual(window.active?.id, plan.last)
                output.append(Sample(visible: visible, parked: parked, step: step, iteration: iteration,
                                     switches: plan.count, elapsedMs: Double(end-start) / 1e6, cpuMs: cpuMS))
            }
        }
        return output
    }

    func testTabTiming() async throws {
        guard let path = ProcessInfo.processInfo.environment["SEARCH_TAB_SAMPLES"] else {
            throw XCTSkip("Local benchmark. Set SEARCH_TAB_SAMPLES to enable.")
        }
        var samples: [Sample] = []
        for (visible, parked) in [(12, 0), (118, 0), (418, 0), (118, 300)] {
            samples += try await run(visible: visible, parked: parked)
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
