import Foundation
import XCTest
@testable import Search

/// A write killed before its rename leaves `.<name>.<turn>.writing` beside
/// the file, with the same rows: Clear History takes it with the rest
///, but not one a write of this run may still be filling.
@MainActor
final class BackupsWipeStrayTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private let files = FileManager.default
    private lazy var library = isolatedLibrary()

    private func stray(_ name: String, age: TimeInterval) throws -> URL {
        let url = library.folder.appendingPathComponent(name)
        try files.createDirectory(at: library.folder, withIntermediateDirectories: true)
        try Data(#"{"tabs":["#.utf8).write(to: url)
        try files.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    func testRecoveryAndWipesCannotCrossApplicationRoots() throws {
        let second = isolatedLibrary()
        let a = library.folder.appendingPathComponent("windows.json")
        let b = second.folder.appendingPathComponent("windows.json")
        let firstData = Data("11".utf8), secondData = Data("22".utf8)
        library.writer.writeJSON(11, to: a, now: true)
        second.writer.writeJSON(22, to: b, now: true)
        let broken = Data("{".utf8)
        try broken.write(to: b)

        // Even explicitly passing the wrong path must not quarantine it.
        XCTAssertNil(library.writer.recover(b) { _ in true })
        library.backups.setAside(b, .forGood)
        XCTAssertEqual(try Data(contentsOf: b), broken)
        XCTAssertEqual(second.writer.recover(b) { $0 == secondData }, secondData)
        try files.removeItem(at: a)
        XCTAssertEqual(library.writer.recover(a) { $0 == firstData }, firstData)

        library.backups.wipe()
        XCTAssertNil(library.writer.recover(a) { _ in true })
        XCTAssertEqual(second.writer.recover(b) { $0 == secondData }, secondData)
    }

    func testClearHistoryTakesAStrayLeftByACrash() throws {
        let old = try stray(".session-\(UUID().uuidString).json.4711.writing", age: 3600)
        let fresh = try stray(".history.json.12.writing", age: 0)
        defer { try? files.removeItem(at: fresh) }
        library.backups.wipe()
        XCTAssertFalse(files.fileExists(atPath: old.path), "a crash's stray survives Clear History")
        XCTAssertTrue(files.fileExists(atPath: fresh.path), "a write in progress lost its file")
    }
}
