import WebKit
import XCTest

/// The caller keeps this delegate alive until its WebKit expectation settles.
@MainActor
final class NavigationExpectation: NSObject, WKNavigationDelegate {
    private let loaded: XCTestExpectation

    init(_ loaded: XCTestExpectation) { self.loaded = loaded }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded.fulfill()
    }
}
