import AppKit
import XCTest
@testable import Search

@MainActor
final class AddressCompletionTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func withEditor(_ test: (NSWindow, NSTextField, NSTextView) throws -> Void) throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 60), styleMask: [],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 30))
        window.contentView?.addSubview(field)
        field.stringValue = "🔎한글"
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
        try test(window, field, editor)
    }

    func testAppKitGetsAUTF16SelectionAfterAnEmoji() throws {
        try withEditor { _, field, editor in
            let insertion = AddressCompletion(field: field, deleting: false)
            XCTAssertTrue(insertion.apply("🧭"))
            XCTAssertEqual(field.stringValue, "🔎한글🧭")
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 4, length: 2))
        }
    }

    private final class Selection: NSObject, AddressSelection {
        var synced = ""
        var start: Int?
        var accepts = true
        func acceptsCompletion(in field: NSTextField) -> Bool { accepts }
        func select(from start: Int, in field: NSTextField) { self.start = start }
    }

    func testDeliveryRequiresTheOriginalCoordinatorAndItsPermission() throws {
        try withEditor { _, field, _ in
            let original = Selection()
            let replacement = Selection()
            field.delegate = original
            let insertion = AddressCompletion(field: field, deleting: false)
            original.accepts = false
            XCTAssertFalse(insertion.apply("hidden"))
            original.accepts = true
            field.delegate = replacement
            XCTAssertFalse(insertion.apply("reused"))
            XCTAssertNil(replacement.start)
            field.delegate = original
            XCTAssertTrue(insertion.apply("🧭"))
            XCTAssertEqual(original.synced, "🔎한글🧭")
            XCTAssertEqual(original.start, 4)
        }
    }

    func testMovedCaretDeletionAndReusedFieldEditorAreLeftAlone() throws {
        try withEditor { window, field, editor in
            let insertion = AddressCompletion(field: field, deleting: false)
            let deleting = AddressCompletion(field: field, deleting: true)
            XCTAssertFalse(deleting.apply("deleted"))
            editor.selectedRange = NSRange(location: 2, length: 0)
            XCTAssertFalse(insertion.apply("moved"))
            let next = NSTextField(frame: NSRect(x: 0, y: 30, width: 330, height: 30))
            next.stringValue = field.stringValue
            window.contentView?.addSubview(next)
            XCTAssertTrue(window.makeFirstResponder(next))
            XCTAssertFalse(insertion.apply("other"))
            XCTAssertEqual(next.stringValue, "🔎한글")
        }
    }

    func testCompositionStartingBeforeOrDuringAQueryKeepsTheMarkedText() throws {
        try withEditor { _, field, editor in
            let first = AddressCompletion(field: field, deleting: false)
            editor.setMarkedText("글", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: NSRange(location: 3, length: 1))
            XCTAssertTrue(editor.hasMarkedText())
            let marked = AddressCompletion(field: field, deleting: false)
            XCTAssertFalse(first.apply("before"))
            XCTAssertTrue(editor.hasMarkedText())
            editor.unmarkText()
            XCTAssertFalse(marked.apply("during"))
            XCTAssertEqual(editor.string, "🔎한글")
        }
    }
}
