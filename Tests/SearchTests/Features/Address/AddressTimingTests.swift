import AppKit
import XCTest
@testable import Search

/// Set SEARCH_FIELD_SAMPLES to an output file for this local timing probe.
/// Use only synthetic visits. Engine requests are explicitly turned off.
@MainActor
final class AddressTimingTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Measurement: Encodable {
        let visits, bookmarks, iteration: Int
        let query: String
        let callMs, elapsedMs, gapMs, cpuMs: Double
        let result: [String]
    }

    @MainActor private final class Gap {
        var last = DispatchTime.now().uptimeNanoseconds
        var longest: UInt64 = 0
        func sample(_ now: UInt64) {
            longest = max(longest, now - last)
            last = now
        }
    }

    private func measure(_ words: [String], _ browser: Browser, visits: Int, bookmarks: Int,
                         iteration: Int) async throws -> Measurement {
        let gap = Gap()
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                gap.sample(DispatchTime.now().uptimeNanoseconds)
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        let cpu = clock()
        let start = DispatchTime.now().uptimeNanoseconds
        gap.last = start
        var pending: Task<Void, Never>?
        for text in words {
            pending = browser.userTyped(text)
        }
        let returned = DispatchTime.now().uptimeNanoseconds
        await pending?.value
        let end = DispatchTime.now().uptimeNanoseconds
        gap.sample(end)
        watch.cancel()
        let cpuMs = 1000 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
        await watch.value
        let query = try XCTUnwrap(words.last)
        let expected = browser.placeOffers(for: query)
        XCTAssertEqual(browser.typed, query)
        XCTAssertEqual(browser.offers, expected.offers)
        XCTAssertEqual(browser.ending, expected.ending)
        return Measurement(visits: visits, bookmarks: bookmarks, iteration: iteration,
                           query: words.count > 1 ? "burst" : query, callMs: Double(returned-start)/1e6,
                           elapsedMs: Double(end-start)/1e6, gapMs: Double(gap.longest)/1e6, cpuMs: cpuMs,
                           result: browser.offers.map(\.id) + [browser.ending ?? ""])
    }

    private func run(visits: Int, bookmarks: Int) async throws -> [Measurement] {
        _ = NSApplication.shared
        let profile = testWindows.directory.profiles.add(named: "Field timing")
        defer { testWindows.directory.profiles.delete(profile.id) }
        let browser = testWindows.makeWindow(record: WindowRecord(space: profile.home))
        defer { browser.closeAll() }
        let prefs = browser.prefs
        let settings = (prefs.engineSuggests, prefs.commandBar, prefs.searchesSites)
        defer { (prefs.engineSuggests, prefs.commandBar, prefs.searchesSites) = settings }
        prefs.engineSuggests = false
        prefs.commandBar = false
        prefs.searchesSites = true
        let history = browser.history
        history.settleLoad()
        for i in 0..<visits {
            let url = try XCTUnwrap(URL(string: "https://site\(i % 50).example.test/articles/\(i)"))
            history.take(url, title: i % 5 == 0 ? "대한민국 뉴스 \(i)" : "Reading swift documentation \(i)",
                         count: i % 29 + 1, last: Date(timeIntervalSinceNow: -Double(i * 300)))
        }
        browser.bookmarks.adopt(try (0..<bookmarks).map { i in
            let url = try XCTUnwrap(URL(string: "https://book\(i % 50).example.test/articles/\(i)"))
            return Bookmark.site(i % 4 == 0 ? "대한민국 자료 \(i)" : "Swift documentation \(i)", url)
        })
        browser.editing = true
        browser.typed = "warmup"
        try await Task.sleep(for: .milliseconds(200))
        let burst = (1...8).map { String("document".prefix($0)) }
        let queries = [["site2"], ["swift"], ["swfit"], ["대한민국"], ["대한국민"], ["zzunknown"], burst]
        var results: [Measurement] = []
        for iteration in 0..<10 {
            for index in queries.indices {
                results.append(try await measure(queries[(index+iteration) % queries.count],
                                                  browser, visits: visits, bookmarks: bookmarks, iteration: iteration))
            }
        }
        return results
    }

    func testFieldTiming() async throws {
        guard let output = ProcessInfo.processInfo.environment["SEARCH_FIELD_SAMPLES"] else {
            throw XCTSkip("Set SEARCH_FIELD_SAMPLES to measure the address field")
        }
        var results: [Measurement] = []
        for (visits, bookmarks) in [(100, 50), (2000, 0), (2000, 5000)] {
            results += try await run(visits: visits, bookmarks: bookmarks)
        }
        try JSONEncoder().encode(results).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
