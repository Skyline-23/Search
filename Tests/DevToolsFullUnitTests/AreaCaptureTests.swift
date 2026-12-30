import AppKit
import Combine
import WebKit
import XCTest
@testable import DevToolsFull

final class AreaCaptureTests: XCTestCase {
    @MainActor
    func testASelectionPublishesOnceAfterRemovalAndCancellationPublishesNothing() throws {
        _ = NSApplication.shared
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 160))
        func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: .init(x: x, y: y), modifierFlags: [],
                                            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
                                            clickCount: 1, pressure: 1))
        }
        let replaced = DeveloperAreaCapture.begin(on: page)
        var closed = 0
        var received: [CGRect] = []
        let cancelled = replaced.selections.sink(receiveCompletion: { _ in closed += 1 },
                                                  receiveValue: { received.append($0) })
        let layer = DeveloperAreaCapture.begin(on: page)
        XCTAssertNil(replaced.superview)
        XCTAssertEqual(closed, 1)
        XCTAssertTrue(received.isEmpty)
        let selected = layer.selections.sink(receiveCompletion: { _ in closed += 1 }, receiveValue: {
            XCTAssertNil(layer.superview)
            received.append($0)
        })
        layer.mouseDown(with: try mouse(.leftMouseDown, x: 20, y: 10))
        layer.mouseUp(with: try mouse(.leftMouseUp, x: 90, y: 50))
        layer.cancelOperation(nil)
        XCTAssertEqual(received, [CGRect(x: 20, y: 10, width: 70, height: 40)])
        XCTAssertEqual(closed, 2)
        withExtendedLifetime((cancelled, selected)) {}
    }

    @MainActor
    func testClosingOneInspectorRemovesItsSelectionAndLeavesTheOtherPageAlone() async throws {
        _ = NSApplication.shared
        func open() -> (DeveloperTools, WKWebView, DeveloperToolsSession) {
            let tools = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
            let session = tools.open(web: web, panel: .console)
            session.captureAreaScreenshot()
            return (tools, web, session)
        }
        func count(_ web: WKWebView) -> Int { web.subviews.compactMap { $0 as? DeveloperAreaCapture }.count }

        let (left, first, session) = open()
        let (right, other, _) = open()
        defer { left.close(); right.close() }
        XCTAssertEqual(count(first), 1)
        XCTAssertEqual(count(other), 1)
        session.captureAreaScreenshot()
        XCTAssertEqual(count(first), 1)
        let closing = left.close()
        XCTAssertEqual(count(first), 0)
        XCTAssertEqual(count(other), 1)
        session.captureAreaScreenshot()
        XCTAssertEqual(count(first), 0)
        await closing?.value
        await right.close()?.value
        XCTAssertEqual(count(other), 0)
    }
}
