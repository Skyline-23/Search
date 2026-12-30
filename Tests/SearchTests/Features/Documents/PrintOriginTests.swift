import AppKit
import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class PrintOriginTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testLeavingTheOriginResetsTheBlockEvenWhenTheNextPageNeverPrints() async throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let tab = try XCTUnwrap(browser.active)
        let page = LocalPageServer.Page(type: "text/html", body: "<title>Print</title>")
        let a = try LocalPageServer(["/one": page, "/two": page])
        defer { a.stop() }
        let b = try LocalPageServer(["/other": page])
        defer { b.stop() }
        func visit(_ url: URL) async throws {
            tab.go(to: url)
            for _ in 0..<250 {
                if tab.committed == url { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("No document committed")
        }
        try await visit(a.url("/one"))
        let operation = NSPrintOperation(view: NSView())
        var answers = 0
        for _ in 0..<2 {
            let sheet = PrintSheet(tab)
            let response = sheet.dismissed.sink { answers += 1 }
            sheet.printOperationDidRun(operation, success: false, contextInfo: nil)
            withExtendedLifetime(response) {}
        }
        XCTAssertEqual(answers, 2)
        XCTAssertFalse(PrintSheet.allows(tab))
        try await visit(a.url("/two"))
        XCTAssertFalse(PrintSheet.allows(tab))
        let old = PrintSheet(tab)
        let reply = old.dismissed.sink { answers += 1 }
        try await visit(b.url("/other"))
        old.printOperationDidRun(operation, success: false, contextInfo: nil)
        withExtendedLifetime(reply) { XCTAssertEqual(answers, 3) }
        XCTAssertNil(tab.printCancellations)
        try await visit(a.url("/one"))
        XCTAssertTrue(PrintSheet.allows(tab))
    }
}
