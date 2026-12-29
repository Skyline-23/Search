import Foundation
import XCTest
@testable import Search

final class FileWriterTests: XCTestCase {
    private struct Paused: FileSnapshot {
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)

        func encoded() -> Data? {
            started.signal()
            guard resume.wait(timeout: .now() + 5) == .success else { return nil }
            return Data("stale".utf8)
        }
    }

    private struct Invalid: FileSnapshot {
        func encoded() -> Data? { nil }
    }

    private var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    @MainActor
    func testErasingASpacePreventsAnInFlightSaveFromRecreatingItsSession() throws {
        let folder = root
        defer { try? FileManager.default.removeItem(at: folder) }
        let space = UUID()
        let file = folder.appendingPathComponent("session-\(space.uuidString).json")
        let writer = FileWriter(backups: nil)
        let rows = DiskSessionRows(backups: Backups(root: folder), writer: writer)
        let old = Paused()
        writer.write(old, to: file)
        XCTAssertEqual(old.started.wait(timeout: .now() + 3), .success)
        rows.erase(space, .forGood)
        old.resume.signal()
        writer.drain()
        XCTAssertEqual(writer.pendingFileCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testQuitSaveOvertakesAStalledEncoderWithoutResurrectingItsTicket() throws {
        let folder = root
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tabs.json")
        let writer = FileWriter(backups: nil)
        let old = Paused()
        writer.write(old, to: file)
        XCTAssertEqual(old.started.wait(timeout: .now() + 3), .success)
        writer.writeJSON(["new"], to: file, now: true)
        XCTAssertEqual(writer.pendingFileCount, 1) // the old encoder
        old.resume.signal()
        writer.drain()
        XCTAssertEqual(writer.pendingFileCount, 0)
        XCTAssertEqual(try Data(contentsOf: file), Data(#"["new"]"#.utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["tabs.json"])
    }

    func testRemovalCancelsPendingWritesAndLaterSaveWinsOverPendingRemoval() throws {
        let folder = root
        defer { try? FileManager.default.removeItem(at: folder) }
        let toDelete = folder.appendingPathComponent("one.json")
        let toKeep = folder.appendingPathComponent("two.json")
        let writer = FileWriter(backups: nil)
        writer.writeJSON(1, to: toDelete, now: true)
        let old = Paused()
        writer.write(old, to: toDelete)
        XCTAssertEqual(old.started.wait(timeout: .now() + 3), .success)
        writer.remove(toDelete)
        writer.remove(toKeep)
        writer.writeJSON(2, to: toKeep, now: true)
        old.resume.signal()
        writer.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: toDelete.path))
        XCTAssertEqual(try Data(contentsOf: toKeep), Data("2".utf8))
        XCTAssertEqual(writer.pendingFileCount, 0)
    }

    private final class PausedBackup: ProfileFileBackups, Sendable {
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)

        func before(replacing file: URL, bytes: Int) {}
        func restore(_ file: URL, reads: (Data) -> Bool) -> Data? { nil }
        func wrote(_ file: URL, _ data: Data) {
            guard file.lastPathComponent == "held.json" else { return }
            started.signal()
            _ = resume.wait(timeout: .now() + 5)
        }
    }

    func testAnotherFilesBackupDoesNotBlockAnImmediateSave() throws {
        let backup = PausedBackup()
        let writer = FileWriter(backups: backup)
        let folder = root
        defer { try? FileManager.default.removeItem(at: folder) }
        writer.writeJSON(1, to: folder.appendingPathComponent("held.json"))
        XCTAssertEqual(backup.started.wait(timeout: .now() + 3), .success)
        let file = folder.appendingPathComponent("immediate.json")
        writer.writeJSON(2, to: file, now: true)
        XCTAssertEqual(writer.pendingFileCount, 1)
        backup.resume.signal()
        writer.drain()
        XCTAssertEqual(try Data(contentsOf: file), Data("2".utf8))
        XCTAssertEqual(writer.pendingFileCount, 0)
    }

    func testFailedEncodesAndDeletedProfilesDoNotAccumulateFileKeys() {
        let writer = FileWriter(backups: nil)
        let folder = root
        for index in 0..<128 {
            let file = folder.appendingPathComponent("\(index).json")
            if index.isMultiple(of: 2) { writer.remove(file) }
            else { writer.write(Invalid(), to: file) }
        }
        writer.drain()
        XCTAssertEqual(writer.pendingFileCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testTwoCompositionsCanSaveIndependentlyWhileOneEncoderIsBlocked() throws {
        let left = FileWriter(backups: nil)
        let right = FileWriter(backups: nil)
        let first = root
        let second = root
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let pending = Paused()
        left.write(pending, to: first.appendingPathComponent("session.json"))
        XCTAssertEqual(pending.started.wait(timeout: .now() + 3), .success)
        let file = second.appendingPathComponent("session.json")
        right.writeJSON(2, to: file)
        right.drain()
        XCTAssertEqual(left.pendingFileCount, 1)
        XCTAssertEqual(right.pendingFileCount, 0)
        pending.resume.signal()
        left.drain()
        XCTAssertEqual(try Data(contentsOf: file), Data("2".utf8))
    }
}
