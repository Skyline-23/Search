import WebKit
import XCTest
@testable import Search

/// These optional methods live outside the extensions that declare the
/// conformances. Calling them directly in Swift can work even when WebKit
/// cannot see a method after its SDK signature changes.
final class BrowserDelegateTests: XCTestCase {
    @MainActor func testWebKitCanReachOptionalBrowserCallbacks() {
        for name in [
            "_webView:getWindowFrameWithCompletionHandler:",
            "_webView:queryPermission:forOrigin:completionHandler:",
            "webView:decidePolicyForNavigationAction:preferences:decisionHandler:",
            "webView:decidePolicyForNavigationResponse:decisionHandler:",
            "webView:didReceiveAuthenticationChallenge:completionHandler:",
            "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:",
            "webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:",
        ] {
            XCTAssertTrue(Browser.instancesRespond(to: NSSelectorFromString(name)), name)
        }
    }

    @MainActor func testSecondaryWebViewsKeepTheirNavigationAndCapturePolicies() {
        let policy = "webView:decidePolicyForNavigationAction:decisionHandler:"
        let response = "webView:decidePolicyForNavigationResponse:decisionHandler:"
        let capture = "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:"
        let display = "_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:"
        let query = "_webView:queryPermission:forOrigin:completionHandler:"
        func check(_ delegate: NSObject.Type, _ selectors: [String]) {
            for name in selectors {
                XCTAssertTrue(delegate.instancesRespond(to: NSSelectorFromString(name)), "\(delegate).\(name)")
            }
        }
        check(SVGIcons.self, [policy])
        check(MeetPiPWindow.self, [policy, capture, "_webView:getWindowFrameWithCompletionHandler:"])
        check(ExtensionAuth.Quiet.self, [
            policy, response, capture, display,
            "webView:didReceiveAuthenticationChallenge:completionHandler:",
            "webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:",
            "_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:",
            "_webView:requestNotificationPermissionForSecurityOrigin:decisionHandler:",
        ])
        if #available(macOS 15.4, *) {
            check(ExtensionDevtoolsHost.self, [policy])
            check(ExtensionPageDelegate.self, [display])
            check(ExtensionPopup.self, [policy, capture, display, query])
            check(ExtensionOffscreen.self, [policy, response, capture, display, query])
        }
    }
}
