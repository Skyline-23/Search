import XCTest
@testable import Search

@MainActor
final class FileImportsTests: XCTestCase {
    func testQuitCancelsOnlyThisApplicationsWorkersAndWaitsForBothCompletions() {
        let app = FileImports(), other = FileImports()
        let first = ImportFile.Control(), second = ImportFile.Control(), independent = ImportFile.Control()
        let a = UUID(), b = UUID()
        XCTAssertTrue(app.start(a, control: first))
        XCTAssertTrue(app.start(b, control: second))
        XCTAssertFalse(app.start(a, control: independent))
        XCTAssertTrue(other.start(a, control: independent))
        app.beginTermination()
        XCTAssertTrue(first.isCancelled)
        XCTAssertTrue(second.isCancelled)
        XCTAssertFalse(independent.isCancelled)
        XCTAssertFalse(app.start(UUID(), control: ImportFile.Control()))
        app.finish(a)
        XCTAssertTrue(app.isBusy)
        app.finish(b)
        XCTAssertFalse(app.isBusy)
        XCTAssertTrue(other.isBusy)
        XCTAssertFalse(other.isTerminating)
    }
}
