import AppKit
import XCTest
@testable import DevToolsFull

final class ConsoleMenuTests: XCTestCase {
    @MainActor
    func testNestedRowTargetsStayWithinTheConsoleThatReceivedTheClick() {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 320, height: 180)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let rows = NSView(frame: bounds)
        window.contentView?.addSubview(rows)
        let message = ConsoleMenuAnchor.AnchorView(frame: bounds)
        let property = ConsoleMenuAnchor.AnchorView(frame: NSRect(x: 20, y: 20, width: 50, height: 30))
        rows.addSubview(message)
        rows.addSubview(property)
        let other = ConsoleMenuAnchor.AnchorView(frame: NSRect(x: 22, y: 22, width: 8, height: 8))
        window.contentView?.addSubview(other)
        let point = NSPoint(x: 25, y: 25)
        XCTAssertTrue(ConsoleMenuAnchor.innermost(at: point, in: rows) === property)
        property.isHidden = true
        XCTAssertTrue(ConsoleMenuAnchor.innermost(at: point, in: rows) === message)
        message.removeFromSuperview()
        XCTAssertNil(ConsoleMenuAnchor.innermost(at: point, in: rows))
    }
}
