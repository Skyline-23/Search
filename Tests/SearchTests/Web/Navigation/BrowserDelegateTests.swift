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
}
