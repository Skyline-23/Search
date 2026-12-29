import AppKit
import XCTest
@testable import Search

/// #2519: with the keyboard in the Web Inspector, ⌘F and the page's other
/// keys go to the inspector first, as they go to a page (WindowKeys.pageFirst).
/// WebKit's inspector classes are named WKInspector…; stand-ins here.
final class WKInspectorStandInView: NSView {}

@MainActor
final class InspectorKeysTests: XCTestCase {
    func testTheInspectorsOwnViewAndWhatIsInIt() {
        let inspector = WKInspectorStandInView()
        let inside = NSView()
        inspector.addSubview(inside)
        XCTAssertTrue(WindowKeys.inInspector(inspector))
        XCTAssertTrue(WindowKeys.inInspector(inside))
    }

    func testAnythingElseIsNot() {
        XCTAssertFalse(WindowKeys.inInspector(nil))
        XCTAssertFalse(WindowKeys.inInspector(NSView()))
        XCTAssertFalse(WindowKeys.inInspector(NSTextView()))
        XCTAssertFalse(WindowKeys.inInspector(NSWindow()))
    }
}
