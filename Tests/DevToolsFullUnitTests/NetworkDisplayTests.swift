import XCTest
@testable import DevToolsFull

final class NetworkDisplayTests: XCTestCase {
    @MainActor
    func testLayoutRestoresButSelectionDoesNotCrossDocks() {
        let saved = DevMemoryDefaults()
        var changed = DeveloperNetworkView.Options(defaults: saved)
        changed.bigRows = true
        changed.groupByFrame = true
        changed.showOverview = false
        changed.customHeaders = ["Example"]
        changed.columnWidths = ["status": 120]
        changed.listWidth = 280
        changed.selection = "row"
        changed.query = "page"
        let sameHost = DeveloperNetworkView.Options(defaults: saved)
        XCTAssertTrue(sameHost.bigRows)
        XCTAssertTrue(sameHost.groupByFrame)
        XCTAssertFalse(sameHost.showOverview)
        XCTAssertEqual(sameHost.listWidth, 280)
        XCTAssertEqual(sameHost.customHeaders, ["Example"])
        XCTAssertEqual(sameHost.columnWidths["status"], 120)
        XCTAssertNil(sameHost.selection)
        XCTAssertEqual(sameHost.query, "")
        let other = DeveloperNetworkView.Options(defaults: DevMemoryDefaults())
        XCTAssertFalse(other.bigRows)
        XCTAssertTrue(other.showOverview)
        XCTAssertNil(other.listWidth)
        XCTAssertEqual(other.customHeaders, [])
    }
}
