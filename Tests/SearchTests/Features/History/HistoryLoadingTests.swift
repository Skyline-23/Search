import Foundation
import XCTest
@testable import Search

@MainActor
final class HistoryLoadingTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func fixture() throws -> TestLibrary {
        let library = isolatedLibrary()
        try FileManager.default.createDirectory(at: library.folder, withIntermediateDirectories: true)
        let rows: [[String: Any]] = (0..<2_000).map { i in
            let url = "https://site\(i).example/article/\(i)"
            return ["url": url, "key": url, "title": "Page \(i) " + String(repeating: "x", count: 350),
                    "count": 1, "last": Date().timeIntervalSinceReferenceDate]
        }
        try JSONSerialization.data(withJSONObject: rows).write(to: library.historyFile)
        return library
    }

    func testInitReturnsBeforeLoadingAndKeepsAnEarlyVisit() async throws {
        let library = try fixture()
        let history = library.history()
        XCTAssertTrue(history.everything().isEmpty, "History.init should not wait for disk loading")
        let early = try XCTUnwrap(URL(string: "https://early.example/"))
        history.record(early, title: "Early")
        for _ in 0..<2_000 {
            if history.everything(matching: "site1999.example").count == 1 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(history.everything(matching: "site1999.example").count, 1)
        XCTAssertEqual(history.everything(matching: "early.example").count, 1)
        XCTAssertTrue(history.suggestions(for: "site1999.example").contains { $0.url.host() == "site1999.example" })
        XCTAssertTrue(history.suggestions(for: "early.example").contains { $0.url == early })
        history.flush()
    }

    func testHistoryInitTiming() throws {
        let library = try fixture()
        var times: [Double] = []
        for _ in 0..<7 {
            let start = Date()
            let history = library.history()
            times.append(Date().timeIntervalSince(start) * 1_000)
            history.flush()
        }
        print("History.init ms: \(times), median \(times.sorted()[times.count / 2])")
    }

    /// An extension removing a page or a range just after launch: what is
    /// still only in the file goes too, once it is read.
    func testWhatAnExtensionRemovesWhileTheFileIsReadGoes() async throws {
        let library = try fixture()
        let gate = DispatchSemaphore(value: 0)
        let one = library.history(.blockedFile(gate))
        let range = library.history(.blockedFile(gate))
        one.forget(at: "https://site0.example/article/0")
        range.forget(from: Date(timeIntervalSinceNow: -3600), to: Date(timeIntervalSinceNow: 3600))
        gate.signal(); gate.signal()
        // Both readers use the same file. Settle both before either
        // retirement can remove it, without repeatedly sorting the visits.
        await one.finishLoading()
        await range.finishLoading()
        XCTAssertNil(one.trace(at: "https://site0.example/article/0"))
        XCTAssertEqual(one.everything().count, 1_999)
        one.retire()
        range.flush()
        XCTAssertTrue(range.everything().isEmpty)
        range.retire()
    }

    func testEarlyChangesWaitForTheFileAndReplayInOrder() async throws {
        let library = try fixture()
        let file = library.historyFile
        let original = try Data(contentsOf: file)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let history = library.history(.blockedFile(gate))
        let visited = try XCTUnwrap(URL(string: "https://site0.example/article/0"))
        let imported = try XCTUnwrap(URL(string: "https://site1.example/article/1"))
        let renamed = try XCTUnwrap(URL(string: "https://site2.example/article/2"))
        let forgotten = try XCTUnwrap(URL(string: "https://site3.example/article/3"))
        let early = try XCTUnwrap(URL(string: "https://early.example/"))
        history.record(visited, title: "Again")
        history.take(imported, title: "Imported", count: 30, last: Date())
        history.retitle(renamed, "Renamed")
        history.forget(History.identity(for: forgotten))
        history.record(early, title: "Early")
        history.settle()

        // Let the normal delayed write fire while the read is held back.
        try await Task.sleep(nanoseconds: 1_800_000_000)
        XCTAssertEqual(try Data(contentsOf: file), original)
        gate.signal()
        history.flush()
        let rows = history.everything()
        XCTAssertEqual(rows.first { $0.url == visited }?.count, 2)
        XCTAssertEqual(rows.first { $0.url == imported }?.count, 30)
        XCTAssertEqual(rows.first { $0.url == renamed }?.title, "Renamed")
        XCTAssertFalse(rows.contains { $0.url == forgotten })
        XCTAssertTrue(rows.contains { $0.url == early })
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        let urls = Set(saved.compactMap { $0["url"] as? String })
        XCTAssertTrue(urls.contains(visited.absoluteString))
        XCTAssertTrue(urls.contains(imported.absoluteString))
        XCTAssertTrue(urls.contains(early.absoluteString))
        XCTAssertFalse(urls.contains(forgotten.absoluteString))
    }

    func testSeedingSeesOnlyVisitsBeforeTheTransferInEitherLoadOrder() throws {
        let early = try XCTUnwrap(URL(string: "https://early.example/a"))
        let later = try XCTUnwrap(URL(string: "https://later.example/b"))
        for sourceFirst in [true, false] {
            let source = isolatedLibrary().history()
            let destination = isolatedLibrary().history()
            defer { source.retire(); destination.retire() }

            // No main queue turn between construction, edits and settlement.
            source.record(early, title: "Before")
            destination.takeAll(from: source)
            source.forget()
            source.record(later, title: "After")

            (sourceFirst ? source : destination).settleLoad()
            (sourceFirst ? destination : source).settleLoad()
            XCTAssertEqual(source.everything().map(\.url), [later])
            XCTAssertEqual(destination.everything().map(\.url), [early])
        }
    }

    func testClearDuringLoadingWinsAndTheNextVisitIsKept() throws {
        let library = try fixture()
        let file = library.historyFile
        let history = library.history()
        history.forget()
        let early = try XCTUnwrap(URL(string: "https://after-clear.example/"))
        history.record(early, title: "After clear")
        history.flush()
        XCTAssertEqual(history.everything().map(\.url), [early])
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        XCTAssertEqual(saved.compactMap { $0["url"] as? String }, [early.absoluteString])
    }

    func testRetirementDuringLoadingNeverRestoresTheFile() throws {
        let library = try fixture()
        let file = library.historyFile
        let history = library.history()
        history.record(try XCTUnwrap(URL(string: "https://early.example/")), title: "Early")
        history.retire()
        history.flush()
        library.writer.drain()
        XCTAssertTrue(history.everything().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testCorruptFileIsQuarantinedBeforeEarlyVisitIsWritten() throws {
        let library = try fixture()
        let file = library.historyFile
        let prefix = file.deletingPathExtension().lastPathComponent + ".unreadable-"
        let bad = Data("not json".utf8)
        try bad.write(to: file)
        let history = library.history()
        let early = try XCTUnwrap(URL(string: "https://early.example/"))
        history.record(early, title: "Early")
        history.flush()
        let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        let quarantined = try XCTUnwrap(names.first { $0.hasPrefix(prefix) })
        XCTAssertEqual(try Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent(quarantined)), bad)
        XCTAssertEqual(history.everything().map(\.url), [early])
    }
}
