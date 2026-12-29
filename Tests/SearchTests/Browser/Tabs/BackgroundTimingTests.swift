import AppKit
import XCTest
@testable import Search

/// Repeated decisions about visibility during title, address and icon changes.
/// No rendering, web process or actual redraw delays are part of this timing.
@MainActor
final class BackgroundTimingTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Sample: Encodable {
        let visible, parked, checks, iteration: Int
        let elapsedMs: Double
    }

    private func measure(row: Int, parked: Int) throws -> [Sample] {
        let window = testWindows.makeWindow(record: WindowRecord())
        defer { window.closeAll() }
        while window.tabs.count < row { window.insert(Tab(services: testWindows.pageServices, space: Space.firstID), at: window.tabs.count) }
        let front = try XCTUnwrap(window.tabs.first)
        window.activeID = front.id
        let away = (0..<parked).map { _ in Tab(services: testWindows.pageServices, space: Space.firstID) }
        if !away.isEmpty { window.parked[UUID()] = Parked(tabs: away, active: nil) }
        let all = window.tabs + away
        let checks = [front, all[row-1], all[all.count / 2], all[all.count-1]]
        var samples = [Sample]()
        for iteration in 0..<14 {
            var total = 0
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<256 {
                for tab in checks where window.keepsBehind(tab) { total += 1 }
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            XCTAssertEqual(total, 3 * 256)
            samples.append(.init(visible: row, parked: parked, checks: 256 * checks.count, iteration: iteration,
                                 elapsedMs: Double(elapsed) / 1e6))
        }
        return samples
    }

    func testVisibility() throws {
        guard let output = ProcessInfo.processInfo.environment["SEARCH_BACKGROUND_SAMPLES"] else {
            throw XCTSkip("Set SEARCH_BACKGROUND_SAMPLES to measure background row checks")
        }
        _ = NSApplication.shared
        var samples = [Sample]()
        for (row, away) in [(12, 0), (118, 0), (418, 0), (118, 300)] {
            samples += try measure(row: row, parked: away)
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
