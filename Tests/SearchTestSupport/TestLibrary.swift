import Foundation
import Combine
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
    var folder: URL { backups.root }
    let writer: FileWriter
    let backups: Backups
    let settings: UserDefaults
    let changes = PassthroughSubject<Bookmarks, Never>()

    init(in folder: URL, settings: UserDefaults) {
        let backups = Backups(root: folder)
        self.backups = backups
        self.writer = FileWriter(backups: backups)
        self.settings = settings
    }

    func bookmarks(_ file: String = "bookmarks.json", changes: PassthroughSubject<Bookmarks, Never>? = nil,
                   prepare: any BookmarkMerging = BookmarkMergeWorker()) -> Bookmarks {
        Bookmarks(file: folder.appendingPathComponent(file), writer: writer, backups: backups, settings: settings,
                  changes: changes ?? self.changes, prepare: prepare)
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
        let library = TestLibrary(in: folder, settings: settings ?? isolatedSettings())
        addTeardownBlock { @MainActor in
            library.writer.drain()
            try? FileManager.default.removeItem(at: folder)
        }
        return library
    }
}
