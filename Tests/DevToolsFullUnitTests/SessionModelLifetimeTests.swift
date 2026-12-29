import XCTest
@testable import DevToolsFull

final class SessionModelLifetimeTests: XCTestCase {
    @MainActor
    func testClosingOneInspectionReleasesItsCachesAndNeverRepopulatesThem() {
        let left = DeveloperSessionModels()
        let right = DeveloperSessionModels()
        weak var history: DeveloperPerformanceHistoryStore?
        weak var document: DeveloperQuickSource?
        history = left.history
        document = left.quickSource
        XCTAssertTrue(history === left.history)
        XCTAssertTrue(document === left.quickSource)
        let other = right.history
        XCTAssertFalse(other === history)
        left.close()
        XCTAssertNil(history)
        XCTAssertNil(document)
        XCTAssertTrue(other === right.history)
        let late = left.history
        XCTAssertFalse(late === left.history)
        left.close()
        XCTAssertTrue(other === right.history)
    }
}
