import Combine
import HistorySearch
import XCTest
@testable import Search

@MainActor
final class HistoryImportTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private actor Interleaved: HistoryMerging {
        private var action: (@MainActor @Sendable () -> Void)?
        private let worker = HistoryMergeWorker()
        private(set) var merges = 0

        init(_ action: @escaping @MainActor @Sendable () -> Void) { self.action = action }

        func merge(_ places: ArraySlice<Chromium.Place>, into index: HistoryLedger,
                   control: ImportFile.Control?) async -> HistoryLedger? {
            let candidate = await worker.merge(places, into: index, control: control)
            merges += 1
            let run = action
            action = nil
            await run?()
            return candidate
        }
    }

    private func fresh() -> History {
        let store = History(file: "merge-\(UUID()).json", read: { _ in nil })
        addTeardownBlock { @MainActor in store.retire() }
        return store
    }

    private func places(_ n: Int) -> [Chromium.Place] {
        let time = Date()
        return (0..<n).map { i in
            Chromium.Place(url: URL(string: "https://site\(i).example/read")!, title: "Read \(i)",
                           count: 1 + i, last: time.addingTimeInterval(-Double(i)))
        }
    }

    func testVisitDuringMergeSurvivesAndDeletedPagesNeverReappear() async {
        let store = fresh()
        let selected = URL(string: "https://removed.example/doc")!
        let new = URL(string: "https://during.example/page")!
        store.record(selected, title: "Gone")
        let worker = Interleaved {
            store.forget(keys: [History.identity(for: selected)])
            store.record(new, title: "Also here")
        }
        let accepted = await HistoryImport(worker: worker).apply(places(50), to: store)
        let merges = await worker.merges
        XCTAssertGreaterThan(merges, 1)
        XCTAssertEqual(accepted, 50)
        XCTAssertEqual(store.everything().count, 51)
        XCTAssertTrue(store.everything(matching: "removed.example").isEmpty)
        XCTAssertEqual(store.everything(matching: "during.example").first?.url, new)
        XCTAssertTrue(store.suggestions(for: "removed.example").isEmpty)
    }

    func testRetirementRejectsAnInFlightCandidate() async {
        let store = fresh()
        let worker = Interleaved { store.retire() }
        let accepted = await HistoryImport(worker: worker).apply(places(30), to: store)
        XCTAssertEqual(accepted, 0)
        XCTAssertTrue(store.everything().isEmpty)
    }

    func testCancellationBeforeCommitKeepsThePreviousLedger() async {
        let store = fresh()
        let control = ImportFile.Control()
        let worker = Interleaved { control.cancel() }
        let count = await HistoryImport(worker: worker).apply(places(700), to: store, control: control)
        XCTAssertEqual(count, 0)
        XCTAssertTrue(store.everything().isEmpty)
    }

    func testFileCancellationAfterACompletedCheckpointKeepsOnlyThatBatch() async {
        let store = fresh()
        await store.finishLoading()
        let control = ImportFile.Control()
        var notifications = 0
        let sub = store.objectWillChange.sink { notifications += 1 }
        var progress = [Int]()
        let accepted = await HistoryImport(worker: HistoryMergeWorker()).apply(places(700), to: store, control: control) { count in
            progress.append(count)
            control.cancel()
        }
        XCTAssertEqual(accepted, 200)
        XCTAssertEqual(progress, [200])
        XCTAssertEqual(store.everything().count, 200)
        XCTAssertEqual(notifications, 1)
        withExtendedLifetime(sub) {}
    }

    func testWholeBrowserImportPublishesOneConsistentResult() async {
        let store = fresh()
        await store.finishLoading()
        let source = places(600)
        var updates = 0
        let sub = store.objectWillChange.sink { updates += 1 }
        let accepted = await HistoryImport(worker: HistoryMergeWorker()).apply(source, to: store)
        XCTAssertEqual(accepted, 600)
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(store.everything().map(\.url), source.map(\.url))
        XCTAssertEqual(store.everything().map(\.count), source.map(\.count))
        withExtendedLifetime(sub) {}
    }
}
