import AppKit
import WebKit
import XCTest
@testable import Search

@MainActor
final class DocumentFocusTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private final class Frame: NSObject, WKScriptMessageHandler {
        var value: WKFrameInfo?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            value = message.frameInfo
        }
    }

    func testOnlyTheLatestFieldCanFinishMeasuringItsFrame() async throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = browser.newTab()
        let prefs = browser.prefs
        let saved = prefs.fillsCards
        defer { prefs.fillsCards = saved }
        prefs.fillsCards = true
        let view = tab.web
        let frame = Frame()
        let controller = view.configuration.userContentController
        controller.add(frame, contentWorld: Web.world, name: "captureFocus")
        defer { controller.removeScriptMessageHandler(forName: "captureFocus", contentWorld: Web.world) }
        let site = try XCTUnwrap(URL(string: "https://shop.example.com/checkout"))
        view.loadSimulatedRequest(URLRequest(url: site), responseHTML: "<title>Checkout</title>")
        let limit = Date().addingTimeInterval(5)
        while (tab.committed != site || view.isLoading) && Date() < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(tab.committed, site)
        _ = try await view.evaluateJavaScript("webkit.messageHandlers.captureFocus.postMessage(1); true", in: nil, contentWorld: Web.world)
        let info = try XCTUnwrap(frame.value)
        let rect = ["x": 0.0, "y": 0.0, "w": 80.0, "h": 22.0]
        // Both requests reach WebKit in the same turn. The offset from the
        // earlier sign-in must not replace the payment box after it answers.
        tab.signInFrameFocus(info, body: ["rect": rect, "visit": "name", "typed": "reader"])
        XCTAssertTrue(tab.signInFrameFocused)
        tab.cardFrameFocus(info, body: ["rect": rect, "card": "cc-name", "box": 3])
        XCTAssertTrue(tab.cardFrameFocused)
        XCTAssertFalse(tab.signInFrameFocused)
        _ = try await view.evaluateJavaScript("document.readyState", in: nil, contentWorld: Web.world)
        tab.signInFrameMoved(.zero)
        XCTAssertEqual(tab.fieldVisit, "card shop.example.com 3")
        XCTAssertEqual(tab.fieldTyped, "")
        tab.signInFrameFocus(info, body: ["rect": rect, "visit": "again"])
        tab.didCommit()
        _ = try await view.evaluateJavaScript("document.readyState", in: nil, contentWorld: Web.world)
        XCTAssertNil(tab.fieldVisit)
        XCTAssertNil(tab.fieldFrame)
    }

    func testDocumentChangeForgetsFocusButKeepsSignInAndOtherTabs() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = browser.newTab()
        let other = Tab(services: browser.pageServices)
        XCTAssertNotEqual(tab.id, other.id)
        let site = try XCTUnwrap(URL(string: "https://login.example/"))
        tab.formSession.submit(on: site, user: "reader", password: "fixture", updateOnly: false, newPassword: false)
        let request = try XCTUnwrap(tab.formSession.current())
        for page in [tab, other] {
            page.fieldFrameHost = "login.example"
            page.fieldVisit = "box"
            page.fieldFocused(.zero, typed: "rea")
        }

        tab.didCommit()
        XCTAssertEqual(tab.fieldTyped, "")
        XCTAssertNil(tab.fieldVisit)
        XCTAssertNil(tab.fieldFrameHost)
        XCTAssertEqual(tab.formSession.current(), request)
        XCTAssertEqual(other.fieldTyped, "rea")
        XCTAssertEqual(other.fieldVisit, "box")
        XCTAssertEqual(other.fieldFrameHost, "login.example")
        other.close()
        XCTAssertEqual(other.fieldTyped, "")
        XCTAssertNil(other.fieldVisit)
        XCTAssertNil(other.fieldFrameHost)
    }
}
