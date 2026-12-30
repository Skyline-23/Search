@testable import FolderSync
import FolderSyncTestSupport
import Foundation
import XCTest

/// Exercise the on-disk format and merge without an application, a
/// preferences domain, a real cloud directory or a shared device.
final class FolderMergeTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("search-merge-\(UUID().uuidString)", isDirectory: true)

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func mac(_ device: String, _ items: [String: String] = [:], scope: String = "app") -> FolderPeer {
        FolderPeer(device, items, scope: scope, folder: folder)
    }

    // MARK: - the merge

    func testEditsOnTwoMacsBothArrive() {
        let a = mac("A", ["x": "1"]), b = mac("B")
        settle([a, b], from: 1000)
        a.items["a-only"] = "a"
        b.items["b-only"] = "b"
        settle([a, b], from: 2000)
        XCTAssertEqual(a.items, ["x": "1", "a-only": "a", "b-only": "b"])
        XCTAssertEqual(b.items, a.items)
    }

    func testTheLaterEditOfOneItemWins() {
        let a = mac("A", ["name": "\"Work\""]), b = mac("B")
        settle([a, b], from: 1000)
        a.items["name"] = "\"Office\""
        b.items["name"] = "\"Studio\""
        // A passes first, B a second later: B's edit is the later one.
        a.pass(at: 2000)
        b.pass(at: 2001)
        settle([a, b], from: 2002)
        XCTAssertEqual(a.items["name"], "\"Studio\"")
        XCTAssertEqual(b.items["name"], "\"Studio\"")
    }

    func testADeletionTravelsAndStaysDeleted() {
        let a = mac("A", ["keep": "1", "drop": "2"]), b = mac("B")
        settle([a, b], from: 1000)
        XCTAssertEqual(b.items["drop"], "2")
        a.items["drop"] = nil
        settle([a, b], from: 2000)
        XCTAssertNil(b.items["drop"])
        XCTAssertNil(a.items["drop"])
        XCTAssertEqual(b.items["keep"], "1")
        // Still a tombstone in every file, so a third Mac doesn't bring it back.
        XCTAssertNil(a.base?["drop"]?.v)
        XCTAssertNotNil(a.base?["drop"])
    }

    func testAnEditAfterADeletionBringsItBackAndADeletionAfterAnEditWins() {
        let a = mac("A", ["x": "1"]), b = mac("B")
        settle([a, b], from: 1000)
        // A deletes, then B edits later, before seeing the deletion.
        a.items["x"] = nil
        a.pass(at: 2000)
        b.items["x"] = "2"
        b.pass(at: 2005)
        settle([a, b], from: 2010)
        XCTAssertEqual(a.items["x"], "2")
        XCTAssertEqual(b.items["x"], "2")
        // B edits, then A deletes later: gone.
        b.items["x"] = "3"
        b.pass(at: 3000)
        a.items["x"] = nil
        a.pass(at: 3005)
        settle([a, b], from: 3010)
        XCTAssertNil(a.items["x"])
        XCTAssertNil(b.items["x"])
    }

    func testAMacWhoseClockIsBehindStillWinsWithAnEditMadeAfterItSawTheValue() {
        let a = mac("A", ["x": "1"]), b = mac("B")
        b.skew = 3600 // an hour ahead
        settle([a, b], from: 1000)
        b.items["x"] = "from B"
        b.pass(at: 2000) // stamped about 5600
        a.pass(at: 2001) // A sees it
        XCTAssertEqual(a.items["x"], "from B")
        a.items["x"] = "from A" // A's clock says 2002, behind B's stamp
        settle([a, b], from: 2002)
        XCTAssertEqual(a.items["x"], "from A")
        XCTAssertEqual(b.items["x"], "from A")
    }

    func testAMacJoiningTakesWhatIsAgreedAndAddsWhatOnlyItHas() {
        let a = mac("A", ["set:look": "\"dark\"", "space:shared": "\"A's name\""])
        a.pass(at: 1000) // alone in the folder: its values are the folder's
        // A late Mac with every setting at its default and one thing of its own.
        let b = mac("B", ["set:look": "\"light\"", "space:shared": "\"B's name\"", "space:b": "\"mine\""])
        settle([b, a], from: 5000)
        XCTAssertEqual(b.items["set:look"], "\"dark\"")
        XCTAssertEqual(b.items["space:shared"], "\"A's name\"")
        XCTAssertEqual(a.items["space:b"], "\"mine\"")
        XCTAssertEqual(a.items, b.items)
    }

    func testTheFirstMacInAnEmptyFolderStampsItsValues() {
        let a = mac("A", ["x": "1"])
        let merged = a.pass(at: 1000)
        XCTAssertEqual(merged["x"]?.t, 1000)
    }

    func testTheMergeIsTheSameInAnyOrder() {
        let maps: [[String: SyncEntry]] = [
            ["k": SyncEntry(v: "1", t: 5, d: "A"), "j": SyncEntry(v: nil, t: 3, d: "A")],
            ["k": SyncEntry(v: "2", t: 5, d: "B"), "j": SyncEntry(v: "x", t: 3, d: "A")],
            ["k": SyncEntry(v: "0", t: 4, d: "C"), "i": SyncEntry(v: "y", t: 1, d: "C")],
        ]
        let one = SyncMerge.merge(maps)
        XCTAssertEqual(SyncMerge.merge(maps.reversed()), one)
        XCTAssertEqual(SyncMerge.merge([maps[1], maps[2], maps[0]]), one)
        XCTAssertEqual(one["k"]?.v, "2") // same time: the device id decides
        XCTAssertNil(one["j"]?.v) // same time and device: the deletion
    }

    func testANewPassWithNothingChangedChangesNothing() {
        let a = mac("A", ["x": "1"]), b = mac("B", ["y": "2"])
        settle([a, b], from: 1000)
        let before = a.base
        let written = try? Data(contentsOf: a.file)
        let after = a.pass(at: 9000)
        XCTAssertEqual(after, before)
        let again = (try? Data(contentsOf: a.file)).flatMap { SyncMerge.decode($0, scope: "app") }
        XCTAssertEqual(again?.items, written.flatMap { SyncMerge.decode($0, scope: "app") }?.items)
    }

    func testOldDeletionsAreForgotten() {
        let year = SyncMerge.tombstoneLife
        let map = ["gone": SyncEntry(v: nil, t: 10, d: "A"), "recent": SyncEntry(v: nil, t: year, d: "A"),
                   "here": SyncEntry(v: "1", t: 10, d: "A")]
        let kept = SyncMerge.prune(map, now: year + 100)
        XCTAssertNil(kept["gone"])
        XCTAssertNotNil(kept["recent"])
        XCTAssertNotNil(kept["here"])
    }

    // MARK: - files that can't be trusted

    func testDamagedAndForeignFilesAreIgnoredAndDeleteNothing() throws {
        let a = mac("A", ["x": "1", "y": "2"])
        a.pass(at: 1000)
        let dir = folder.appendingPathComponent("app")
        try Data("{not json".utf8).write(to: dir.appendingPathComponent("broken.json"))
        try Data().write(to: dir.appendingPathComponent("empty.json"))
        // A newer format, and a file of another profile's folder copied in.
        let newer = SyncFile(format: 99, device: "N", name: nil, scope: "app", written: 1, items: ["x": SyncEntry(v: nil, t: 1e12, d: "N")])
        try SyncMerge.encode(newer)!.write(to: dir.appendingPathComponent("N.json"))
        let elsewhere = SyncFile(format: 1, device: "P", name: nil, scope: "profile-other", written: 1, items: ["y": SyncEntry(v: nil, t: 1e12, d: "P")])
        try SyncMerge.encode(elsewhere)!.write(to: dir.appendingPathComponent("P.json"))
        // A readable file with one bad stamp: that entry alone is left out.
        let odd = SyncFile(format: 1, device: "O", name: nil, scope: "app", written: 1,
                           items: ["x": SyncEntry(v: nil, t: -5, d: "O"), "z": SyncEntry(v: "3", t: 2000, d: "O")])
        try SyncMerge.encode(odd)!.write(to: dir.appendingPathComponent("O.json"))
        a.pass(at: 3000)
        XCTAssertEqual(a.items, ["x": "1", "y": "2", "z": "3"])
        XCTAssertNil(SyncMerge.decode(Data("[]".utf8), scope: "app"))
    }
}
