import XCTest
@testable import DevToolsFull

final class NetworkDisplayTests: XCTestCase {
    func testHARClocksKeepTheMillisecondPrecisionOfEachArchive() throws {
        let first = DeveloperHAR.Dates()
        let other = DeveloperHAR.Dates()
        let raw = Date(timeIntervalSince1970: 1_777_512_251.0009)
        XCTAssertEqual(first.string(from: raw), "2026-04-30T01:24:11.001Z")
        let instant = try XCTUnwrap(other.date(from: "2026-04-30T10:24:11.123456+09:00"))
        XCTAssertEqual(first.string(from: instant), "2026-04-30T01:24:11.123Z")
        XCTAssertEqual(other.date(from: "2026-04-30T01:24:11Z"), Date(timeIntervalSince1970: 1_777_512_251))
        XCTAssertNil(other.date(from: "not-a-date"))
    }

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
