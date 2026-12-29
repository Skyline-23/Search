import AppKit
import XCTest
@testable import Search

/// Exercise the app's menu validation and its undo capture independently.
/// The fixture has no views, no network and one profile.
@MainActor
final class MoveTimingTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Sample: Encodable {
        let tabs, iteration, count: Int
        let phase: String
        let elapsedMs, cpuMs: Double
    }

    func testMoveTiming() async throws {
        guard let path = ProcessInfo.processInfo.environment["SEARCH_MOVE_SAMPLES"] else {
            throw XCTSkip("Local benchmark. Set SEARCH_MOVE_SAMPLES to enable.")
        }
        _ = NSApplication.shared
        var samples = [Sample]()
        let window = testWindows.makeWindow(record: WindowRecord())
        defer { window.closeAll() }
        for size in [12, 118, 418] {
            while window.tabs.count < size { window.insert(Tab(services: window.pageServices), at: window.tabs.count) }
            XCTAssertEqual(window.tabs.count, size)
            let first = try XCTUnwrap(window.tabs.first)
            let last = try XCTUnwrap(window.tabs.last)
            for iteration in 0..<12 {
                for phase in ["move", "validate"] {
                    let count = phase == "move" ? 8 : 32
                    await Task.yield()
                    var valid = 0
                    let cpu = clock()
                    let start = DispatchTime.now().uptimeNanoseconds
                    if phase == "move" {
                        for _ in 0..<count {
                            window.undoableMove {
                                var row = window.tabs
                                row.swapAt(0, size - 1)
                                window.rearrangeTabs(row)
                            }
                        }
                    } else {
                        for _ in 0..<count where window.canUndoMove { valid += 1 }
                    }
                    let end = DispatchTime.now().uptimeNanoseconds
                    let used = Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC)
                    XCTAssertEqual(valid, phase == "move" ? 0 : count)
                    XCTAssertTrue(window.canUndoMove)
                    XCTAssertTrue(window.tabs.first === first)
                    XCTAssertTrue(window.tabs.last === last)
                    samples.append(Sample(tabs: size, iteration: iteration, count: count, phase: phase,
                                          elapsedMs: Double(end - start) / 1e6, cpuMs: used))
                }
            }
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
