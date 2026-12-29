import XCTest
@testable import DevToolsFull

final class SessionModelLifetimeTests: XCTestCase {
    @MainActor
    func testClosingOneInspectionReleasesItsCachesAndNeverRepopulatesThem() {
        let choices = SourceFormattingChoices()
        let left = DeveloperSessionModels()
        let right = DeveloperSessionModels()
        weak var history: DeveloperPerformanceHistoryStore?
        weak var document: DeveloperQuickSource?
        history = left.history
        document = left.quickSource(choices: choices)
        XCTAssertTrue(history === left.history)
        XCTAssertTrue(document === left.quickSource(choices: choices))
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
