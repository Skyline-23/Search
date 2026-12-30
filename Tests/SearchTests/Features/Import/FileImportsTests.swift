import XCTest
@testable import Search

@MainActor
final class FileImportsTests: XCTestCase {
    func testQuitCancelsOnlyThisApplicationsWorkersAndWaitsForBothCompletions() {
        let app = FileImports(reader: ImportFileReader()), other = FileImports(reader: ImportFileReader())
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

    private struct PausedReader: ImportReading {
        let entered: XCTestExpectation
        let resume = DispatchSemaphore(value: 0)

        func read(_ url: URL, control: ImportFile.Control) throws -> ImportFile.Found {
            entered.fulfill()
            guard !Thread.isMainThread else { throw Failure.blockedUI }
            guard resume.wait(timeout: .now() + 5) == .success else { throw Failure.timeout }
            // Model a read which cannot stop until it has returned.
            return ImportFile.Found()
        }

        enum Failure: Error { case blockedUI, timeout }
    }

    func testCancellationRejectsALateReadAndKeepsTheUIAvailable() async throws {
        let reader = PausedReader(entered: expectation(description: "Worker entered the read"))
        let transfers = FileImports(reader: reader)
        let request = UUID()
        let control = ImportFile.Control()
        XCTAssertTrue(transfers.start(request, control: control))
        let task = Task { try await transfers.read(URL(fileURLWithPath: "/fixture"), for: request) }
        await fulfillment(of: [reader.entered], timeout: 3)
        task.cancel()
        XCTAssertTrue(control.isCancelled)
        XCTAssertTrue(transfers.isBusy)
        reader.resume.signal()
        do {
            _ = try await task.value
            XCTFail("The cancelled import must not reach the library")
        } catch is CancellationError {}
        transfers.finish(request)
        XCTAssertFalse(transfers.isBusy)
    }
}
