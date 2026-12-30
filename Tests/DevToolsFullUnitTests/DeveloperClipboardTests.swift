import AppKit
import SearchPluginAPI
import XCTest
@testable import DevToolsFull

@MainActor
private final class InspectorTestBoard: NSObject, SearchDevToolsPasteboard {
    private var board: NSPasteboard?
    var isOpen: Bool { board != nil }
    var pasteboard: NSPasteboard {
        if let board { return board }
        let next = NSPasteboard.withUniqueName()
        board = next
        return next
    }

    isolated deinit { board?.releaseGlobally() }
}

extension DeveloperTools {
    convenience init(defaults: UserDefaults, owner: DeveloperDockOwner?,
                     folders: any InspectorFolders = InspectorTestFolders()) {
        self.init(defaults: defaults, owner: owner, clipboard: DeveloperClipboard(source: InspectorTestBoard()),
                  folders: folders)
    }
}

final class DeveloperClipboardTests: XCTestCase {
    @MainActor
    func testCopyOnlyOpensTheRequestingInspectorsBoardAndReplacesAllFormats() {
        let board = InspectorTestBoard()
        let other = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        let tools = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil, clipboard: DeveloperClipboard(source: board),
                                   folders: InspectorTestFolders())
        other.clipboard.copy("other")
        XCTAssertFalse(board.isOpen)
        let data = ConsoleStyledCopy.rtf(NSAttributedString(string: "one"))
        XCTAssertNotNil(data)
        tools.clipboard.copy("one", rtf: data)
        XCTAssertNotEqual(board.pasteboard.name, .general)
        XCTAssertEqual(board.pasteboard.data(forType: .rtf), data)
        XCTAssertEqual(tools.clipboard.text, "one")
        tools.clipboard.copy("two")
        XCTAssertNil(board.pasteboard.data(forType: .rtf))
        XCTAssertEqual(tools.clipboard.text, "two")
        XCTAssertEqual(other.clipboard.text, "other")
    }
}
