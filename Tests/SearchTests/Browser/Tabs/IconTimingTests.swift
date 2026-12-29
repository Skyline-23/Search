import Combine
import AppKit
import XCTest
@testable import Search

/// Measure the production icon delivery subscription, with restored pages still asleep.
@MainActor
final class IconTimingTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private struct Sample: Encodable {
        let count, domains, notifications, iteration: Int
        let elapsedMs, cpuMs: Double
    }

    private func measure(_ count: Int, domains: Int) throws -> [Sample] {
        let browser = testWindows.makeWindow(record: WindowRecord())
        testWindows.register(browser)
        defer { testWindows.discard(browser) }
        let sites = PassthroughSubject<String, Never>()
        let windows = browser.windows
        windows.observeIconSites(sites.eraseToAnyPublisher())
        defer { windows.observeIconSites(browser.pageServices.display.icons.changedSites) }
        let row = count / 2 + 6
        let hosts = (0..<domains).map { "s\($0).example.test:8080" }
        func load(_ tab: Tab, at i: Int) throws {
            let url = try XCTUnwrap(URL(string: "https://\(i.isMultiple(of: 3) ? "www." : "")\(hosts[i % domains])/a/\(i)"))
            tab.restore(url: url, title: "Page \(i)")
        }
        while browser.tabs.count < row { browser.insert(Tab(services: testWindows.pageServices, space: Space.firstID), at: browser.tabs.count) }
        for (i, tab) in browser.tabs.enumerated() { try load(tab, at: i) }
        let parked = try (row..<count).map { i -> Tab in
            let tab = Tab(services: testWindows.pageServices, space: Space.firstID)
            try load(tab, at: i)
            return tab
        }
        browser.parked[UUID()] = Parked(tabs: parked, active: nil)
        let notices = (0..<24).map { hosts[$0 % domains] }
        var samples = [Sample]()
        for iteration in 0..<12 {
            let cpu = clock()
            let start = DispatchTime.now().uptimeNanoseconds
            for site in notices { sites.send(site) }
            let end = DispatchTime.now().uptimeNanoseconds
            let used = clock() - cpu
            samples.append(Sample(count: count, domains: domains, notifications: notices.count,
                                  iteration: iteration, elapsedMs: Double(end - start) / 1e6,
                                  cpuMs: Double(used) * 1000 / Double(CLOCKS_PER_SEC)))
        }
        XCTAssertEqual(browser.tabs.count + browser.parkedTabs.count, count)
        XCTAssertTrue(parked.allSatisfy { $0.built == nil })
        return samples
    }

    func testDelivery() throws {
        guard let output = ProcessInfo.processInfo.environment["SEARCH_ICON_SAMPLES"] else {
            throw XCTSkip("Set SEARCH_ICON_SAMPLES to measure restored tab icon delivery")
        }
        _ = NSApplication.shared
        var samples = [Sample]()
        for count in [118, 418] {
            for sites in [50, 1] { samples += try measure(count, domains: sites) }
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
