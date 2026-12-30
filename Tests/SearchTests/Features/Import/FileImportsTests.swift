import XCTest
@testable import Search

@MainActor
final class FileImportsTests: XCTestCase {
    func testQuitCancelsOnlyThisApplicationsWorkersAndWaitsForBothCompletions() {
        let app = FileImports(reader: ImportFileReader(), archives: SearchArchiveReader())
        let other = FileImports(reader: ImportFileReader(), archives: SearchArchiveReader())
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
        let transfers = FileImports(reader: reader, archives: SearchArchiveReader())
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

    private struct LateArchive: ImportReading {
        let started: XCTestExpectation
        let release = DispatchSemaphore(value: 0)

        func read(_ request: SearchArchive.Request, control: ImportFile.Control) throws -> SearchArchive? {
            started.fulfill()
            guard !Thread.isMainThread else { throw PausedReader.Failure.blockedUI }
            guard release.wait(timeout: .now() + 5) == .success else { throw PausedReader.Failure.timeout }
            return .settings(.init(SettingsTransfer(sidebar: false)))
        }
    }

    func testTerminationRevokesAnArchiveEvenIfTheDiskReadDoesNotStop() async throws {
        let late = LateArchive(started: expectation(description: "Decoding outside the UI actor"))
        let transfers = FileImports(reader: ImportFileReader(), archives: late)
        let id = UUID()
        XCTAssertTrue(transfers.start(id, control: ImportFile.Control()))
        defer { transfers.finish(id) }
        let request = SearchArchive.Request(file: URL(fileURLWithPath: "/fixture.json"), selection: .automatic)
        let task = Task { try await transfers.read(request, for: id) }
        await fulfillment(of: [late.started], timeout: 3)
        transfers.beginTermination()
        XCTAssertTrue(transfers.isBusy)
        late.release.signal()
        do {
            _ = try await task.value
            XCTFail("An archive returned after termination must never reach the window")
        } catch is CancellationError {}
    }

    func testSettingsAndSpacesStayInTheirSelectedFileFormats() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".JSON")
        defer { try? FileManager.default.removeItem(at: file) }
        let transfers = FileImports(reader: ImportFileReader(), archives: SearchArchiveReader())
        func read(_ selection: SearchArchive.Selection) async throws -> SearchArchive? {
            let id = UUID()
            XCTAssertTrue(transfers.start(id, control: ImportFile.Control()))
            defer { transfers.finish(id) }
            return try await transfers.read(.init(file: file, selection: selection), for: id)
        }
        let settings = SettingsTransfer(sidebar: true, sendsPrivacySignal: false)
        try settings.write(to: file)
        for mode in [SearchArchive.Selection.automatic, .settings] {
            guard case .settings(let review) = try await read(mode) else { return XCTFail("Expected settings") }
            XCTAssertEqual(review.settings, settings)
        }
        let notSpaces = try await read(.spaces)
        if case .some = notSpaces { XCTFail("Settings cannot be imported as spaces") }
        let bundle = SpacesExport.Bundle(profiles: [.init(name: "One", spaces: [.init(name: "Work")])])
        try SpacesExport.json(bundle).write(to: file, options: .atomic)
        for mode in [SearchArchive.Selection.automatic, .spaces] {
            guard case .spaces(let sidebar) = try await read(mode) else { return XCTFail("Expected spaces") }
            XCTAssertEqual(sidebar, SpacesExport.sidebar(bundle))
        }
        let notSettings = try await read(.settings)
        if case .some = notSettings { XCTFail("A settings picker must not import spaces") }
        try Data("{}".utf8).write(to: file, options: .atomic)
        let unrelated = try await read(.automatic)
        if case .some = unrelated { XCTFail("Unrelated JSON must reach the ordinary importer") }
        try SettingsTransfer(version: 2).write(to: file)
        do {
            _ = try await read(.automatic)
            XCTFail("An unsupported settings version must stop before falling back")
        } catch SettingsTransfer.FileError.version {}
        XCTAssertFalse(transfers.isBusy)
    }
}
