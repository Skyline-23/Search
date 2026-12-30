import AppKit
import XCTest
@testable import DevToolsFull

final class InspectorFontsTests: XCTestCase {
    @MainActor private final class Fonts: InspectorFontSource {
        var reads = 0
        var conversions = 0
        var names: [String] = []
        var families: [String] {
            reads += 1
            return names
        }

        func italic(_ base: NSFont) -> NSFont {
            conversions += 1
            return base
        }
    }

    @MainActor
    func testConsoleStyleDoesNotPopulateTheEditorsCatalogueAcrossDocks() {
        let left = Fonts(), right = Fonts()
        left.names = ["C", "A"]
        right.names = ["B"]
        let catalog = InspectorFonts(source: left)
        let other = InspectorFonts(source: right)
        _ = ConsoleStyledCopy(fonts: catalog).font(size: 12, italic: true)
        XCTAssertEqual(left.conversions, 1)
        XCTAssertEqual(left.reads, 0)
        XCTAssertEqual(catalog.installed, ["A", "C"])
        XCTAssertEqual(catalog.installed, ["A", "C"])
        XCTAssertEqual(left.reads, 1)
        XCTAssertEqual(right.reads, 0)
        XCTAssertEqual(other.installed, ["B"])
        XCTAssertEqual(right.conversions, 0)
    }
}
