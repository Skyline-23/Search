import Combine
import AppKit
import XCTest
@testable import Search

@MainActor
final class TabIconsTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }

    func testTheSiteFollowsRestoreRedirectAndReturnToBlank() throws {
        let services = isolatedWindows().pageServices
        let tab = Tab(services: services, space: Space.firstID)
        defer { tab.close() }
        XCTAssertNil(tab.iconSite)
        let first = try XCTUnwrap(URL(string: "https://First.Example:443/article?query=1#top"))
        tab.restore(url: first, title: "Read")
        XCTAssertEqual(tab.iconSite, "first.example")
        let next = try XCTUnwrap(URL(string: "http://localhost:5173/next"))
        tab.setAddressOptimistically(next)
        XCTAssertEqual(tab.iconSite, "localhost:5173")
        tab.forget()
        XCTAssertNil(tab.iconSite)
        tab.setAddressOptimistically(URL(fileURLWithPath: "/article.html"))
        XCTAssertNil(tab.iconSite)
        XCTAssertNil(tab.built)
    }

    func testOnlyASitesOwnRowsAreUpdatedIncludingParkedAndWWW() throws {
        let windows = isolatedWindows()
        let browser = windows.makeWindow(record: WindowRecord())
        windows.register(browser)
        let site = UUID().uuidString.lowercased() + ".example.test"
        let old = NSImage(size: NSSize(width: 16, height: 16))
        func make(_ host: String) throws -> Tab {
            let tab = Tab(services: browser.pageServices, space: browser.spaceID)
            tab.restore(url: try XCTUnwrap(URL(string: "https://\(host)/read")), title: "Test")
            tab.icon = old
            return tab
        }
        let base = try make(site)
        let alias = try make("www." + site)
        let port = try make(site + ":1443")
        let live = try make(site)
        let badge = NSImage(size: NSSize(width: 16, height: 16))
        live.liveIcon = (site, "/read", badge)
        let other = try make("mail." + site)
        browser.insert(base, at: browser.tabs.count)
        browser.insert(other, at: browser.tabs.count)
        browser.parked[UUID()] = Parked(tabs: [alias, port, live], active: nil)
        let elsewhere = isolatedWindows()
        let own = PassthroughSubject<String, Never>()
        let sibling = PassthroughSubject<String, Never>()
        windows.observeIconSites(own.eraseToAnyPublisher())
        elsewhere.observeIconSites(sibling.eraseToAnyPublisher())
        sibling.send(site)
        XCTAssertTrue(base.icon === old && alias.icon === old)
        own.send(site.uppercased())
        XCTAssertNil(base.icon)
        XCTAssertNil(alias.icon)
        XCTAssertTrue(live.icon === badge)
        XCTAssertTrue(other.icon === old && port.icon === old)
        base.icon = old
        own.send("www." + site)
        XCTAssertNil(base.icon)
        windows.observeIconSites(sibling.eraseToAnyPublisher())
        own.send(site + ":1443")
        XCTAssertTrue(port.icon === old)
        sibling.send(site + ":1443")
        XCTAssertNil(port.icon)
        XCTAssertTrue([base, alias, port, live, other].allSatisfy { $0.built == nil })
    }

    func testTwoLivePathsOnOneHostStaySeparate() throws {
        let tab = Tab(services: isolatedWindows().pageServices, space: Space.firstID)
        defer { tab.close() }
        let image = NSImage(size: NSSize(width: 16, height: 16))
        let site = "live-count.example.test"
        tab.setAddressOptimistically(try XCTUnwrap(URL(string: "https://\(site)/first")))
        tab.liveIcon = (site, "/first", image)
        tab.setAddressOptimistically(try XCTUnwrap(URL(string: "https://\(site)/first?q=1")))
        XCTAssertTrue(tab.icon === image)
        tab.setAddressOptimistically(try XCTUnwrap(URL(string: "https://\(site)/second")))
        XCTAssertNil(tab.liveIcon)
        XCTAssertFalse(tab.icon === image)
    }
}
