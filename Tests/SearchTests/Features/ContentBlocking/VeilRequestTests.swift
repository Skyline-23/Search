import AppKit
import WebKit
import XCTest
@testable import Search

@MainActor
final class VeilRequestTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func page(in browser: Browser) async throws -> Tab {
        let server = try LocalPageServer([
            "/test": .init(type: "text/html", body: """
            <!doctype html>
            <div id="ordinary">ordinary</div>
            <div id="stubborn" style="display: block !important">stubborn</div>
            """)
        ])
        defer { server.stop() }
        let url = server.url("/test")
        let tab = browser.open(url, foreground: true)
        tab.web.frame = NSRect(x: 0, y: 0, width: 680, height: 460)
        let end = ContinuousClock.now + .seconds(10)
        while (tab.web.url != url || tab.web.isLoading) && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(tab.web.url, url)
        XCTAssertFalse(tab.web.isLoading)
        return tab
    }

    func testPrivatePickChecksTheActualStyleWithoutSavingTheChoice() async throws {
        _ = NSApplication.shared
        let windows = isolatedWindows()
        let browser = windows.makeWindow(record: WindowRecord(), privateWindow: true)
        windows.register(browser)
        let tab = try await page(in: browser)
        XCTAssertTrue(tab.shy)
        let previous = browser.curtain.byHost
        let ordinary = Veil(selector: "#ordinary", label: "Normal", date: Date())
        let fixed = Veil(selector: "#stubborn", label: "Fixed", date: Date())
        await browser.hidePicked(ordinary, in: tab)?.value
        await browser.hidePicked(fixed, in: tab)?.value
        XCTAssertEqual(tab.passingVeils, [ordinary])
        XCTAssertEqual(browser.curtain.byHost, previous)
    }

    func testAnOldStyleCheckCannotDeleteANewRuleWithTheSameSelector() async throws {
        let browser = libraryWindow()
        let tab = try await page(in: browser)
        let host = try XCTUnwrap(browser.curtain.host(of: tab.address))
        let first = Veil(selector: "#stubborn", label: "First", date: Date())
        let replacement = Veil(selector: first.selector, label: "Different", date: Date())
        let pending = browser.hidePicked(first, in: tab)
        browser.curtain.restore(first, on: host)
        browser.curtain.hide(replacement, on: host)
        defer { browser.curtain.restore(replacement, on: host) }
        await pending?.value
        XCTAssertTrue(browser.curtain.veils(on: host).contains(replacement))
    }
}
