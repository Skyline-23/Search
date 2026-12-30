import FolderSync
import Foundation
import XCTest

final class FolderRecordTests: XCTestCase {
    func testChangesProduceMatchingFilesAndReplayingThemDoesNotWriteAgain() throws {
        let entries = ["set:look": SyncEntry(v: "\"dark\"", t: 9, d: "peer")]
        var records = FolderRecords()
        records.peers = [entries]
        func prepare(name: String, current: [String: String] = [:]) -> (live: [String: String], writes: FolderWrites) {
            records.prepare(current: current, scope: "app", device: "local", name: name, now: 10) { _, _ in true }
        }

        let (live, files) = prepare(name: "Office")
        XCTAssertEqual(live, ["set:look": "\"dark\""])
        records.state = try JSONDecoder().decode([String: SyncEntry].self, from: XCTUnwrap(files.agreement))
        records.published = try XCTUnwrap(SyncMerge.decode(XCTUnwrap(files.outgoing), scope: "app"))
        XCTAssertEqual(records.published?.items, entries)
        XCTAssertEqual(records.state, entries)
        XCTAssertTrue(prepare(name: "Office", current: live).writes.isEmpty)

        let renamed = prepare(name: "Studio", current: live).writes
        XCTAssertNil(renamed.agreement)
        XCTAssertEqual(SyncMerge.decode(try XCTUnwrap(renamed.outgoing), scope: "app")?.name, "Studio")
        records.published = nil
        let missing = prepare(name: "Office", current: live).writes
        XCTAssertNil(missing.agreement)
        XCTAssertEqual(SyncMerge.decode(try XCTUnwrap(missing.outgoing), scope: "app")?.items, entries)
    }

    func testAnUnknownPeerRecordNeverBecomesADeletion() throws {
        var records = FolderRecords()
        records.state = ["future": SyncEntry(v: "new", t: 2, d: "newer")]
        let change = records.prepare(current: [:], scope: "app", device: "local", name: "Office", now: 3) { _, _ in false }
        XCTAssertEqual(change.live, ["future": "new"])
        XCTAssertNil(change.writes.agreement)
        XCTAssertEqual(SyncMerge.decode(try XCTUnwrap(change.writes.outgoing), scope: "app")?.items, records.state)
    }
}
