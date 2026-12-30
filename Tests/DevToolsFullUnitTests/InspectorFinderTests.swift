import Foundation
import XCTest
@testable import DevToolsFull

final class InspectorFinderTests: XCTestCase {
    @MainActor private final class Workspace: InspectorWorkspace {
        var revealed: [[URL]] = []
        func activateFileViewerSelecting(_ urls: [URL]) { revealed.append(urls) }
    }

    @MainActor
    func testTheRequestStaysInItsPluginAndRevealsOnlyTheChosenFile() {
        let left = Workspace(), right = Workspace()
        let first = InspectorFinder(workspace: left)
        let second = InspectorFinder(workspace: right)
        let file = URL(fileURLWithPath: "/sample/one source file.swift")
        first.reveal(file)
        XCTAssertEqual(left.revealed, [[file]])
        XCTAssertTrue(right.revealed.isEmpty)
        second.reveal(file.deletingLastPathComponent())
        XCTAssertEqual(left.revealed, [[file]])
        XCTAssertEqual(right.revealed, [[file.deletingLastPathComponent()]])
    }
}
