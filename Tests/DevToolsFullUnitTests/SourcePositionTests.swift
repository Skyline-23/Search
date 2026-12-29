import AppKit
import Combine
import XCTest
@testable import DevToolsFull

final class SourcePositionTests: XCTestCase {
    @MainActor
    func testInitialSelectionIsRestorableImmediatelyButNotPublishedDuringViewUpdate() async {
        _ = NSApplication.shared
        let first = SourceDocument(text: "one\ntwo", url: "one", type: "Script", choices: .init())
        let other = SourceDocument(text: "three", url: "two", type: "Script", choices: .init())
        let container = SourceContainerView()
        let view = container.textView
        view.document = first
        let selected = expectation(description: "second line ready for the status bar")
        var received: [SourceTextView.Position] = []
        let changes = first.positions.sink { value in
            received.append(value)
            if value.offset == 4 { selected.fulfill() }
        }
        view.show(first.display.text, lineStarts: first.display.lineStarts, id: 0, caret: 4)
        view.setSelectedRange(NSRange(location: 4, length: 0))
        XCTAssertEqual(first.caret, 4)
        XCTAssertTrue(received.isEmpty)
        view.document = other
        view.show(other.display.text, lineStarts: other.display.lineStarts, id: 0, caret: 2)
        XCTAssertEqual(other.caret, 2)
        await fulfillment(of: [selected], timeout: 3)
        changes.cancel()
        XCTAssertEqual(received.last?.line, 2)
        XCTAssertEqual(received.last?.column, 1)
        XCTAssertEqual(first.caret, 4)
        XCTAssertEqual(other.caret, 2)
        SourceCodeView.dismantleNSView(container, coordinator: ())
        view.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertEqual(other.caret, 2)
    }
}
