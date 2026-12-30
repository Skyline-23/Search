import Foundation
import XCTest
@testable import Search

/// Consent and extension precedence depend on the installed extensions.
final class ExtensionProxyTests: XCTestCase {
    /// chrome.proxy.settings.get's levelOfControl while another extension
    /// holds the proxy: one installed later may take over, as in Chrome.
    @available(macOS 15.4, *)
    func testOneInstalledLaterMayTakeTheProxyOver() {
        let order = ["tailchrome", "nordvpn"]
        XCTAssertFalse(ExtensionShims.heldAbove("nordvpn", by: "tailchrome", order: order))
        XCTAssertTrue(ExtensionShims.heldAbove("tailchrome", by: "nordvpn", order: order))
        XCTAssertFalse(ExtensionShims.heldAbove("a", by: "a", order: ["a"]))
        XCTAssertFalse(ExtensionShims.heldAbove("a", by: nil, order: ["a"]))
    }

    /// A private tab's sign-in to a proxy is kept apart from an ordinary
    /// tab's.
    func testOnlyAnExtensionWithChromesPermissionsMayAnswerASignIn() {
        guard #available(macOS 15.4, *) else { return }
        XCTAssertTrue(ExtensionProxyAuth.mayAnswer(["webRequest", "webRequestAuthProvider"]))
        XCTAssertTrue(ExtensionProxyAuth.mayAnswer(["webRequest", "webRequestBlocking"]))
        XCTAssertFalse(ExtensionProxyAuth.mayAnswer(["webRequestAuthProvider"]), "webRequest itself is needed, as in Chrome")
        XCTAssertFalse(ExtensionProxyAuth.mayAnswer(["webRequestBlocking", "proxy"]))
        XCTAssertFalse(ExtensionProxyAuth.mayAnswer(["webRequest", "proxy", "<all_urls>"]))
    }

    func testOnlyAnExtensionThatReachesTheAddressHearsOfASignIn() {
        guard #available(macOS 15.4, *) else { return }
        // The one in control included, as Chrome gates a blocking listener.
        XCTAssertTrue(ExtensionProxyAuth.hears(access: true, inPrivate: false, letIntoPrivate: false))
        XCTAssertFalse(ExtensionProxyAuth.hears(access: false, inPrivate: false, letIntoPrivate: true))
        XCTAssertFalse(ExtensionProxyAuth.hears(access: true, inPrivate: true, letIntoPrivate: false))
        XCTAssertTrue(ExtensionProxyAuth.hears(access: true, inPrivate: true, letIntoPrivate: true))
    }

    /// An extension's proxy is followed only once its user was told about
    /// it: "proxy" among what they said yes to. One added before Search
    /// asked has its setting kept and is asked about first.
    func testAProxyIsFollowedOnlyOnceItWasAllowed() {
        let before = Installed(id: "a", name: "A", version: "1", enabled: true, fromStore: true, permissions: ["proxy", "site:<all_urls>"])
        let after = Installed(id: "b", name: "B", version: "1", enabled: true, fromStore: true, permissions: ["proxy", "search:proxy"])
        XCTAssertFalse(BrowserProxy.allowed(before))
        XCTAssertTrue(BrowserProxy.allowed(after))
    }

    /// An extension added before Search asked about the proxy hasn't
    /// "search:proxy", so an update or reload isn't asking for more for it,
    /// and saying yes to one doesn't turn the proxy on: the proxy question
    /// alone does.
    func testAnUpdateIsntHeldForTheProxyQuestion() throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("extensions need macOS 15.4") }
        let wants = ["proxy", "search:proxy", "site:<all_urls>"]
        XCTAssertEqual(Extensions.unasked(wants, had: ["proxy", "site:<all_urls>"]), ["proxy", "site:<all_urls>"])
        XCTAssertEqual(Extensions.unasked(wants, had: ["proxy", "search:proxy", "site:<all_urls>"]), wants)
        XCTAssertEqual(Extensions.unasked(["tabs"], had: []), ["tabs"])
    }

    /// A no is kept, so the extension isn't asked at every launch, until
    /// it is removed.
    func testANoIsKeptUntilTheExtensionIsRemoved() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "proxy-declined-\(UUID().uuidString)"))
        XCTAssertFalse(BrowserProxy.declined("a", in: defaults))
        BrowserProxy.decline("a", in: defaults)
        BrowserProxy.decline("a", in: defaults)
        XCTAssertTrue(BrowserProxy.declined("a", in: defaults))
        XCTAssertFalse(BrowserProxy.declined("b", in: defaults))
        BrowserProxy.forgetDeclined("a", in: defaults)
        XCTAssertFalse(BrowserProxy.declined("a", in: defaults))
        XCTAssertNil(defaults.stringArray(forKey: "extensions.proxy.declined"))
    }
}
