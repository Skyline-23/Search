import XCTest
@testable import DevToolsFull

final class SourceFileScopeTests: XCTestCase {
    @MainActor
    func testSourceEditsAndMapQueuesBelongOnlyToTheHost() {
        let store = DevMemoryDefaults()
        let first = DeveloperTools(defaults: store, owner: nil)
        let other = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        let name = first.files.snippets.create().name
        first.files.snippets.update(name, text: "sample")
        XCTAssertTrue(first.files.mapQueue === first.files.mapQueue)
        XCTAssertFalse(first.files.mapQueue === other.files.mapQueue)
        XCTAssertFalse(first.files.workspace === other.files.workspace)
        XCTAssertFalse(first.files.overrides === other.files.overrides)
        XCTAssertNil(other.files.snippets.snippet(named: name))
        let reopened = DeveloperTools(defaults: store, owner: nil)
        XCTAssertEqual(reopened.files.snippets.snippet(named: name)?.text, "sample")
    }
}
