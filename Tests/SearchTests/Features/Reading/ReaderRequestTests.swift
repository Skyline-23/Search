import AppKit
import MarkdownRendering
import WebKit
import XCTest
@testable import Search

@MainActor
final class ReaderRequestTests: XCTestCase {
    private var server: LocalPageServer!

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let prose = String(repeating: "<p>" + String(repeating: "Words to read. ", count: 30) + "</p>", count: 5)
        let page = """
        <!doctype html><head><link rel="alternate" type="text/markdown" href="/article.md"></head>
        <body><article><h1>From this page</h1>\(prose)</article></body>
        """
        server = try LocalPageServer([
            "/one": .init(type: "text/html", body: page),
            "/two": .init(type: "text/html", body: page),
            "/article.md": .init(type: "text/markdown", body: "# A twin\n\nVisit [here](next).")
        ])
    }

    override func tearDown() async throws {
        server?.stop()
        server = nil
        try await super.tearDown()
    }

    private func wait(_ message: String, until ready: () async -> Bool) async throws {
        let clock = ContinuousClock()
        let end = clock.now + .seconds(10)
        while !(await ready()) {
            guard clock.now < end else { return XCTFail(message) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func open(in browser: Browser) async throws -> Tab {
        let url = server.url("/one")
        let tab = browser.open(url, foreground: true)
        tab.web.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        try await wait("first document") { tab.web.url == url && !tab.web.isLoading }
        return tab
    }

    func testReadingAppearanceBelongsToTheOwnerOfThePage() async throws {
        let one = isolatedWindows()
        let other = isolatedWindows()
        one.preferences.readerLook = .dark
        XCTAssertEqual(other.preferences.readerLook, .system)
        let pages = [one, other].map { $0.makeWindow(record: WindowRecord()) }
        defer { pages.forEach { $0.closeAll() } }
        for (browser, expected) in zip(pages, ["dark", "system"]) {
            let tab = try await open(in: browser)
            tab.toggleReader()
            try await wait("reading mode") { tab.reader }
            let value = try await tab.web.evaluateJavaScript("document.documentElement.getAttribute('data-office-look') || 'system'")
            XCTAssertEqual(value as? String, expected)
        }
        one.preferences.readerFollowsLook = false
        XCTAssertEqual(one.preferences.readerLook, .light)
        one.preferences.readerFollowsLook = true
        XCTAssertEqual(one.preferences.readerLook, .dark)
    }

    func testArticleUsesTheDeclaredBaseThenRestoresTheLivePage() async throws {
        let windows = isolatedWindows { $0.preferences.readsTwins = true }
        let browser = windows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = try await open(in: browser)
        tab.toggleReader()
        try await wait("reading mode") { tab.reader }
        let href = try await tab.web.evaluateJavaScript("document.querySelector('#office-reader a')?.href || ''")
        XCTAssertEqual(href as? String, server.url("/next").absoluteString)
        tab.toggleReader()
        XCTAssertFalse(tab.reader)
        try await wait("restored document") { !tab.web.isLoading }
        let restored = try await tab.web.evaluateJavaScript("!!document.querySelector('article') && !document.getElementById('office-reader')")
        XCTAssertEqual(restored as? Bool, true)
    }

    func testDisabledTwinsReadTheArticleWithoutFetchingAnotherCopy() async throws {
        let windows = isolatedWindows { $0.preferences.readsTwins = false }
        let browser = windows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = try await open(in: browser)
        tab.toggleReader()
        try await wait("the article on the page") { tab.reader }
        XCTAssertFalse(server.requests.contains("/article.md"))
    }

    /// Simulates a renderer already inside a synchronous parse. It finishes
    /// after cancellation so the caller still has to discard that result.
    private actor Paused: ArticleRendering {
        private var resume: CheckedContinuation<Void, Never>?
        private(set) var cancelled = false
        private(set) var count = 0
        var waiting: Bool { resume != nil }

        func render(_ text: String, base: URL) async -> Markdown.Page {
            count += 1
            if count == 1 {
                await withCheckedContinuation { resume = $0 }
                cancelled = Task.isCancelled
                return Markdown.Page(title: "Stale", html: "<p>Old copy</p>")
            }
            return Markdown.Page(title: "Fresh", html: "<p>New copy</p>")
        }

        func finish() {
            resume?.resume()
            resume = nil
        }
    }

    func testNewDocumentCanFinishBeforeThePreviousRequestReturns() async throws {
        let pause = Paused()
        let windows = isolatedWindows {
            $0.preferences.readsTwins = true
            $0.pages.display.articles = pause
        }
        let browser = windows.makeWindow(record: WindowRecord())
        defer { browser.closeAll(); Task { await pause.finish() } }
        let tab = try await open(in: browser)
        tab.toggleReader()
        tab.toggleReader()
        try await wait("first render") { await pause.waiting }
        let url = server.url("/two")
        tab.go(to: url)
        try await wait("second document") { tab.web.url == url && !tab.web.isLoading }
        tab.toggleReader()
        try await wait("new article") { tab.reader }
        await pause.finish()
        try await wait("old request cancelled") { await pause.cancelled }
        let calls = await pause.count
        XCTAssertEqual(calls, 2)
        let shown = try await tab.web.evaluateJavaScript("document.getElementById('office-reader')?.textContent || ''")
        XCTAssertTrue((shown as? String)?.contains("New copy") == true)
        XCTAssertFalse((shown as? String)?.contains("Old copy") == true)
    }

    func testClosingTheTabCancelsInFlightRendering() async throws {
        let pause = Paused()
        let windows = isolatedWindows {
            $0.preferences.readsTwins = true
            $0.pages.display.articles = pause
        }
        let browser = windows.makeWindow(record: WindowRecord())
        defer { browser.closeAll(); Task { await pause.finish() } }
        let tab = try await open(in: browser)
        tab.toggleReader()
        try await wait("first render") { await pause.waiting }
        browser.close(tab)
        await pause.finish()
        try await wait("close cancels work") { await pause.cancelled }
        XCTAssertFalse(tab.reader)
        XCTAssertNil(tab.built)
    }
}
