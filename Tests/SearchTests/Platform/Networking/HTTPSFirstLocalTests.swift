import WebKit
import XCTest
@testable import Search

/// Try HTTPS first leaves the home network as asked (umbrel.local, 27 Nov).
final class HTTPSFirstLocalTests: XCTestCase {
    @available(macOS 15.2, *)
    @MainActor func testRequestsFollowOnlyTheOwningApplicationsPreferences() throws {
        _ = NSApplication.shared
        let a = isolatedWindows(), b = isolatedWindows()
        a.preferences.triesHTTPSFirst = false
        b.preferences.triesHTTPSFirst = true
        let first = try XCTUnwrap(a.pageServices.configuration(shy: true).defaultWebpagePreferences)
        let second = try XCTUnwrap(b.pageServices.configuration(shy: true).defaultWebpagePreferences)
        XCTAssertNotEqual(first.preferredHTTPSNavigationPolicy, .automaticFallbackToHTTP)
        XCTAssertEqual(second.preferredHTTPSNavigationPolicy, .automaticFallbackToHTTP)

        let url = try XCTUnwrap(URL(string: "http://site.example"))
        a.preferences.triesHTTPSFirst = true
        b.preferences.triesHTTPSFirst = false
        HTTPSFirst.apply(to: first, for: url, on: a.preferences.triesHTTPSFirst)
        HTTPSFirst.apply(to: second, for: url, on: b.preferences.triesHTTPSFirst)
        XCTAssertEqual(first.preferredHTTPSNavigationPolicy, .automaticFallbackToHTTP)
        XCTAssertEqual(second.preferredHTTPSNavigationPolicy, .keepAsRequested)
        HTTPSFirst.apply(to: first, for: try XCTUnwrap(URL(string: "http://nas.home")), on: true)
        XCTAssertEqual(first.preferredHTTPSNavigationPolicy, .keepAsRequested)
    }

    func testLocalNamesAreLeftAsAsked() {
        for address in ["http://umbrel.local", "http://Umbrel.LOCAL/x", "http://umbrel.lan", "http://nas.home:5000",
                        "http://router.home.arpa", "http://pi.localdomain", "http://umbrel", "http://192.168.1.5",
                        "http://[::1]:3000", "http://localhost:3000", "http://app.localhost", "http://x.test"] {
            XCTAssertTrue(HTTPSFirst.local(URL(string: address)!), address)
        }
    }

    func testWebsitesAreUpgraded() {
        for address in ["http://example.com", "http://lan.example.com", "http://homework.com", "http://local.dev"] {
            XCTAssertFalse(HTTPSFirst.local(URL(string: address)!), address)
        }
    }

    func testTypedLANNamesGetHTTP() {
        XCTAssertEqual(Address.url(from: "Umbrel.local")?.absoluteString, "http://Umbrel.local")
        XCTAssertEqual(Address.url(from: "umbrel.lan")?.absoluteString, "http://umbrel.lan")
        XCTAssertEqual(Address.url(from: "nas.home:5000")?.absoluteString, "http://nas.home:5000")
        XCTAssertEqual(Address.url(from: "router.home.arpa")?.absoluteString, "http://router.home.arpa")
        XCTAssertEqual(Address.url(from: "homework.com")?.absoluteString, "https://homework.com")
        XCTAssertEqual(Address.url(from: "lan.example.com")?.absoluteString, "https://lan.example.com")
    }
}
