import XCTest
@testable import DevToolsFull

final class DockOwnerTests: XCTestCase {
    @MainActor
    func testPluginInstancesNeverLookUpAnotherDockOrRetainTheirOwner() {
        let other = FullPlugin()
        var first: FullPlugin? = FullPlugin()
        weak var released: FullPlugin?
        released = first
        let dock = first!.tools
        XCTAssertTrue(dock.owner === first)
        XCTAssertFalse(dock === other.tools)
        XCTAssertNil(dock.detached)
        XCTAssertNil(other.tools.detached)
        first = nil
        XCTAssertNil(released)
        XCTAssertNil(dock.owner)
        XCTAssertTrue(other.tools.owner === other)
    }
}
