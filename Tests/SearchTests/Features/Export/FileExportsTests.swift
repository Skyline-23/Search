import Combine
import Foundation
import XCTest
@testable import Search

@MainActor
final class FileExportsTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func destination(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())-\(name)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testAColdStoreLetsTheMainActorRunAndSavesAllChangesInConfirmationOrder() async throws {
        let file = destination("history.json")
        let gate = DispatchSemaphore(value: 0)
        let row = #"{"url":"https://cold.example/a","key":"https://cold.example/a","title":"A","count":1,"last":780000000}"#
        let cold = History(file: "cold-\(UUID()).json") { _ in
            XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
            return Data("[\(row)]".utf8)
        }
        let warm = History(file: "warm-\(UUID()).json", read: { _ in nil })
        defer { cold.retire(); warm.retire() }
        await warm.finishLoading()
        let exports = FileExports()
        let channel = FileExports.Reports()
        var reports: [String] = []
        let delivery = channel.finished.sink { receipt in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(receipt.file, file)
            reports.append(receipt.message)
        }
        defer { delivery.cancel() }
        let first = exports.save(.history([warm, cold]), to: file, reportingTo: channel)
        let later = exports.save(.bookmarks([Bookmark(title: "Here", url: "https://saved.example/", children: nil)]),
                                 to: file, reportingTo: channel)
        XCTAssertTrue(exports.isSaving)
        // Releasing the disk read itself requires a main-actor turn.
        Task { @MainActor in
            warm.record(URL(string: "https://warm.example/b")!, title: "B")
            cold.record(URL(string: "https://cold.example/c")!, title: "C")
            gate.signal()
        }
        _ = await later.value
        _ = await first.value
        XCTAssertEqual(reports, ["3 pages exported", "1 bookmark exported"])
        XCTAssertFalse(exports.isSaving)
        let roots = try BookmarksFile.parse(String(contentsOf: file, encoding: .utf8))
        XCTAssertEqual(roots.map(\.title), ["Here"])
    }

    func testRetiringDuringAnExportDoesNotOverwriteAnExistingFileWithPartialHistory() async throws {
        let file = destination("history.json")
        let existing = Data("kept".utf8)
        try existing.write(to: file)
        let gate = DispatchSemaphore(value: 0)
        let store = History(file: "retire-\(UUID()).json") { _ in
            XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
            return nil
        }
        let exports = FileExports()
        let task = exports.save(.history([store]), to: file)
        Task { @MainActor in
            store.retire()
            gate.signal()
        }
        let report = await task.value
        XCTAssertTrue(report.hasPrefix("Couldn't save the history"))
        XCTAssertEqual(try Data(contentsOf: file), existing)
        XCTAssertFalse(exports.isSaving)
    }

    func testCancelledReceiptDeliveryDoesNotCancelTheWriteOrNotifyAnotherWindow() async throws {
        let file = destination("saved.html")
        let exports = FileExports()
        let first = FileExports.Reports()
        let sibling = FileExports.Reports()
        let original = first.finished.sink { _ in XCTFail("The closing window stopped observing") }
        let other = sibling.finished.sink { _ in XCTFail("A different window made the export") }
        defer { other.cancel() }
        let saving = exports.save(.bookmarks([Bookmark(title: "Kept", url: "https://kept.example", children: nil)]),
                                  to: file, reportingTo: first)
        original.cancel()
        let message = await saving.value
        XCTAssertEqual(message, "1 bookmark exported")
        let roots = try BookmarksFile.parse(String(contentsOf: file, encoding: .utf8))
        XCTAssertEqual(roots.map(\.title), ["Kept"])
    }

    func testSpacesKeepTheirFormatAndErrorsReachTheCallerOffTheWriteQueue() async throws {
        let bundle = SpacesExport.Bundle(profiles: [.init(name: "One", spaces: [.init(name: "Work")])])
        struct CheckedDestination: ExportDestination {
            func write(_ data: Data, to file: URL) throws {
                XCTAssertFalse(Thread.isMainThread)
                if file.pathExtension == "bad" { throw CocoaError(.fileWriteNoPermission) }
                try data.write(to: file, options: .atomic)
            }
        }
        let exports = FileExports(destination: CheckedDestination())
        let failure = await exports.save(.spaces(bundle), to: destination("test.bad")).value
        XCTAssertTrue(failure.hasPrefix("Couldn't save the spaces"))
        let file = destination("test.JSON")
        let saved = await exports.save(.spaces(bundle), to: file).value
        XCTAssertEqual(saved, "1 space exported")
        XCTAssertEqual(SpacesExport.bundle(try Data(contentsOf: file))?.profiles, bundle.profiles)
        let html = destination("test.html")
        _ = await exports.save(.spaces(bundle), to: html).value
        XCTAssertEqual(try String(contentsOf: html, encoding: .utf8), SpacesExport.html(bundle))
        XCTAssertFalse(exports.isSaving)
    }
}
