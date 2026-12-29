import XCTest
@testable import DevToolsFull

final class PreviewFilesTests: XCTestCase {
    @MainActor
    func testAnInspectionCanOnlyRemoveItsOwnFilesAndCannotWriteAfterClose() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = DeveloperPreviewFiles(in: root)
        let second = DeveloperPreviewFiles(in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        let bytes = Data([1, 2, 3])
        let a = await first.write(bytes, fileExtension: "mp4")
        let b = await second.write(bytes, fileExtension: "mp4")
        let left = try XCTUnwrap(a)
        let right = try XCTUnwrap(b)
        first.remove(right)
        first.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.path))
        XCTAssertEqual(try Data(contentsOf: right), bytes)
        let late = await first.write(bytes, fileExtension: "mp4")
        XCTAssertNil(late)
        second.remove(right)
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.path))
        second.close()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
