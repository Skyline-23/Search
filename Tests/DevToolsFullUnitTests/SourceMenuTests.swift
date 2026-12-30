import AppKit
import XCTest
@testable import DevToolsFull

final class SourceMenuTests: XCTestCase {
    @MainActor
    func testDocumentChangeWithdrawsMenuCommandsEvenWhenAppKitKeepsTheTarget() throws {
        _ = NSApplication.shared
        let host = SourceContainerView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        let view = host.textView
        let first = SourceDocument(text: "", url: "a.js", type: "Script", choices: SourceFormattingChoices())
        let second = SourceDocument(text: "", url: "b.js", type: "Script", choices: SourceFormattingChoices())
        var requests: [String] = []
        view.askQuickOpen = { requests.append($0) }
        view.document = first
        let old = view.item("Line", .quickOpen(":"))
        let target = try XCTUnwrap(old.target)
        let selector = try XCTUnwrap(old.action)
        XCTAssertTrue(NSApp.sendAction(selector, to: target, from: old))
        XCTAssertEqual(requests, [":"])
        view.document = second
        XCTAssertTrue(NSApp.sendAction(selector, to: target, from: old))
        XCTAssertEqual(requests, [":"])
        let current = view.item("Symbol", .quickOpen("@"))
        let currentTarget = try XCTUnwrap(current.target)
        view.document = second
        XCTAssertTrue(NSApp.sendAction(selector, to: currentTarget, from: current))
        XCTAssertEqual(requests, [":", "@"])
        view.document = nil
        XCTAssertTrue(NSApp.sendAction(selector, to: currentTarget, from: current))
        XCTAssertEqual(requests, [":", "@"])
    }
}
