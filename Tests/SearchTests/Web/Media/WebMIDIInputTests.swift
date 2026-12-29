import XCTest
import WebKit
@testable import Search

@MainActor final class WebMIDIInputTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func page(shy: Bool = false) async throws -> (Tab, WKWebView) {
        _ = NSApplication.shared
        let tab = Tab(services: testWindows.pageServices, shy: shy, bench: true)
        let web = tab.web
        web.loadHTMLString("""
        <html><body>
        <script>window.fixtureReady = true</script></body></html>
        """, baseURL: URL(string: "https://example.org/"))
        for _ in 0..<200 {
            if (try? await web.evaluateJavaScript("window.fixtureReady")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        tab.didCommit()
        return (tab, web)
    }

    private func exposed(_ web: WKWebView) async throws -> [String]? {
        try await web.evaluateJavaScript("""
        [typeof navigator.requestMIDIAccess, typeof window.MIDIAccess, typeof window.MIDIInput,
         typeof window.webkit?.messageHandlers?.searchMIDI]
        """) as? [String]
    }

    /// Off by default: pages see no Web MIDI at all, not even its constructors.
    func testOffByDefault() async throws {
        let saved = testWindows.preferences.store.object(forKey: WebMIDI.key)
        defer { testWindows.preferences.store.set(saved, forKey: WebMIDI.key); testWindows.preferences.webMIDI = testWindows.preferences.store.bool(forKey: WebMIDI.key) }
        testWindows.preferences.store.removeObject(forKey: WebMIDI.key)
        XCTAssertFalse(reloadedPreferences().webMIDI)
        testWindows.preferences.webMIDI = false
        let (_, web) = try await page()
        let state = try await exposed(web)
        XCTAssertEqual(state, ["undefined", "undefined", "undefined", "undefined"])
    }

    /// Never in a private tab, even with the setting on.
    func testNeverInPrivateTabs() async throws {
        let old = testWindows.preferences.webMIDI
        defer { testWindows.preferences.webMIDI = old }
        testWindows.preferences.webMIDI = true
        XCTAssertFalse(testWindows.pageServices.midi.offered(shy: true))
        let (_, web) = try await page(shy: true)
        let state = try await exposed(web)
        XCTAssertEqual(state, ["undefined", "undefined", "undefined", "undefined"])
    }

    func testTwoRegistriesCanIndependentlyEnableAndRevokeMIDI() {
        let other = isolatedWindows()
        let a = testWindows.pageServices.midi
        let b = other.pageServices.midi
        XCTAssertFalse(a === b)
        XCTAssertFalse(a.offered(shy: false))
        XCTAssertFalse(b.offered(shy: false))
        testWindows.preferences.webMIDI = true
        XCTAssertTrue(a.offered(shy: false))
        XCTAssertFalse(b.offered(shy: false))
        XCTAssertFalse(a.offered(shy: true))
        other.preferences.webMIDI = true
        testWindows.preferences.webMIDI = false
        XCTAssertFalse(a.offered(shy: false))
        XCTAssertTrue(b.offered(shy: false))
        XCTAssertFalse(b.offered(shy: true))
    }

    /// On: the page has it, the handler stays out of its world, and asking
    /// without a click or key press is refused before any sheet.
    func testOnNeedsAGesture() async throws {
        let old = testWindows.preferences.webMIDI
        defer { testWindows.preferences.webMIDI = old }
        testWindows.preferences.webMIDI = true
        let (_, web) = try await page()
        let state = try await exposed(web)
        XCTAssertEqual(state, ["function", "function", "function", "undefined"])
        let denial = try await web.callAsyncJavaScript("try { await navigator.requestMIDIAccess(); return 'allowed' } catch(e) { return e.name }", contentWorld: .page)
        XCTAssertEqual(denial as? String, "NotAllowedError")
    }
}
