import Foundation
import XCTest
@testable import Search

enum TestHistoryInput: HistoryReading {
    case file
    case bytes(Data?)
    case delayed(DispatchSemaphore, Data?)
    case blockedFile(DispatchSemaphore)

    func read(_ file: URL) -> Data? {
        switch self {
        case .file: return try? Data(contentsOf: file)
        case .bytes(let data): return data
        case let .delayed(gate, data):
            XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
            return data
        case .blockedFile(let gate):
            XCTAssertEqual(gate.wait(timeout: .now() + 15), .success)
            return try? Data(contentsOf: file)
        }
    }
}

/// Reuse the fixture only to reopen the same test's files.
@MainActor
struct TestLibrary {
    let folder: URL
    let writer: FileWriter
    let settings: UserDefaults
    let changes = NotificationCenter()

    func bookmarks(_ file: String = "bookmarks.json", prepare: any BookmarkMerging = BookmarkMergeWorker()) -> Bookmarks {
        Bookmarks(file: folder.appendingPathComponent(file), writer: writer, settings: settings,
                  changes: changes, prepare: prepare)
    }

    var historyFile: URL { folder.appendingPathComponent("history.json") }

    func history(_ input: TestHistoryInput = .file) -> History {
        History(file: historyFile, writer: writer, reader: input)
    }
}

extension XCTestCase {
    @MainActor
    func isolatedLibrary(settings: UserDefaults? = nil) -> TestLibrary {
        TestWorld.enter()
        let folder = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let writer = FileWriter(backups: nil)
        addTeardownBlock {
            writer.drain()
            try? FileManager.default.removeItem(at: folder)
        }
        return TestLibrary(folder: folder, writer: writer, settings: settings ?? isolatedSettings())
    }
}
