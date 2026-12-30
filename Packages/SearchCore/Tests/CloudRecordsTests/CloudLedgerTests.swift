import CloudRecords
import Foundation
import XCTest

final class CloudLedgerTests: XCTestCase {
    func testALedgerFromAnotherMacStartsAgainAsANewDevice() {
        var kept = ICloudLedger(mac: "aaaa")
        kept.joined = true
        kept.values["spaces"] = Data("[]".utf8)
        kept.state = Data("engine".utf8)
        XCTAssertEqual(kept.claimed(by: "aaaa"), kept, "the same Mac keeps everything")
        var older = kept
        older.mac = nil
        XCTAssertEqual(older.claimed(by: "bbbb").device, kept.device, "a ledger from before the fingerprint is this Mac's")
        XCTAssertEqual(older.claimed(by: "bbbb").mac, "bbbb")
        XCTAssertEqual(kept.claimed(by: nil), kept, "no fingerprint, nothing to tell")
        let copied = kept.claimed(by: "bbbb")
        XCTAssertNotEqual(copied.device, kept.device, "a copy gets an id of its own")
        XCTAssertFalse(copied.joined, "and joins again")
        XCTAssertNil(copied.state, "with an engine of its own")
        XCTAssertEqual(copied.mac, "bbbb")
        XCTAssertEqual(copied.folders, true)
        XCTAssertEqual(copied.fresh().mac, "bbbb", "turned off and on, it stays this Mac's")
    }

    /// A ledger from before `unsent`: what iCloud never had, or had only in
    /// an older version, is found by the server's own dates.
    func testAnOlderLedgerFindsWhatNeverWentUp() {
        var ledger = ICloudLedger()
        let saved = Date(timeIntervalSince1970: 1000), key = "pins.\(UUID().uuidString)"
        for name in ["spaces", "settings", key, "bookmarks", "device.OTHER", "newer.thing"] {
            ledger.values[name] = Data("[]".utf8)
            ledger.at[name] = saved.addingTimeInterval(-10)
            ledger.fields[name] = Data(name.utf8)
        }
        XCTAssertEqual(ledger.unconfirmed { _ in saved }, [])
        ledger.at["spaces"] = saved.addingTimeInterval(500)
        ledger.fields[key] = nil
        ledger.fields["bookmarks"] = nil
        ledger.fields["device.OTHER"] = nil
        ledger.fields["newer.thing"] = nil
        XCTAssertEqual(ledger.unconfirmed { _ in saved }, ["spaces", key])
    }

    /// Bookmarks refused before `unsent` was kept: told by what iCloud has.
    func testAnOlderLedgerFindsBookmarksThatNeverWentUp() {
        var ledger = ICloudLedger()
        ledger.values["bookmarks"] = Data("[1]".utf8)
        XCTAssertEqual(ledger.unconfirmed { _ in nil }, [])
        ledger.bookmarks = BookmarkSync(agreed: ["bookmarks": Data("[1]".utf8)])
        XCTAssertEqual(ledger.unconfirmed { _ in nil }, [])
        ledger.bookmarks = BookmarkSync(agreed: ["bookmarks": Data("[]".utf8)])
        XCTAssertEqual(ledger.unconfirmed { _ in nil }, ["bookmarks"])
    }

    func testOldOnDiskKeysRoundTripWithoutOptingIntoNewState() throws {
        let original = Data(#"{"device":"one","joined":true,"at":{},"values":{},"fields":{}}"#.utf8)
        let restored = try JSONDecoder().decode(ICloudLedger.self, from: original)
        XCTAssertEqual(restored.deviceKey, "device.one")
        XCTAssertTrue(restored.joined)
        XCTAssertNil(restored.unsent)
        XCTAssertNil(restored.folders)
        let encoded = try JSONEncoder().encode(restored)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: encoded) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: original) as? NSDictionary)
    }

    func testSeparateOwnersNeverShareAgreementOrPendingRecords() throws {
        let first = ICloudLedger()
        var second = ICloudLedger()
        XCTAssertNotEqual(first.device, second.device)
        second.joined = true
        second.unsent = ["bookmarks"]
        second.bookmarks = BookmarkSync(agreed: ["bookmarks": Data("[]".utf8)])
        let stamp = Date(timeIntervalSince1970: 23)
        XCTAssertTrue(second.offer("settings", Data("{}".utf8), now: stamp))
        XCTAssertEqual(second.arrive("settings", canonical: Data(), at: stamp.addingTimeInterval(-1)), .stale)
        XCTAssertFalse(first.joined)
        XCTAssertTrue(first.values.isEmpty)
        XCTAssertNil(first.bookmarks)
        XCTAssertNil(first.unsent)
        let encoded = try JSONEncoder().encode(second)
        XCTAssertEqual(try JSONDecoder().decode(ICloudLedger.self, from: encoded), second)
    }
}
