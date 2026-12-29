import Foundation

// The regression runner compiles History.swift outside the app target. These
// small stand-ins keep that compile honest while fixing storage to a fresh
// directory made by run.sh.
protocol ObservableObject {}

final class ChangePublisher {
    /// How many changes were announced, for the runner to wait on a load.
    nonisolated(unsafe) static var sent = 0
    func send() { ChangePublisher.sent += 1 }
}

extension ObservableObject {
    var objectWillChange: ChangePublisher { ChangePublisher() }
}

enum AddressCommand {
    case settings

    var title: String { "Settings" }
}

enum Store {
    private static let testRoot: URL = {
        guard let path = ProcessInfo.processInfo.environment["SEARCH_HISTORY_TEST_ROOT"] else {
            fatalError("Run through Tests/HistoryRegression/run.sh to isolate history storage")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }()

    private(set) static var folder = testRoot

    static func use(_ name: String) {
        folder = testRoot.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            fatalError("Could not prepare isolated history store: \(error)")
        }
    }

    static func file(_ name: String) -> URL {
        folder.appendingPathComponent(name)
    }

    static func quarantine(_ url: URL) {
        try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt"))
    }
}

// History schedules its saves itself. Keep this runner's isolated write
// synchronous so savedFile() can inspect the bytes after that delay.
extension History {
    convenience init() {
        self.init(file: Store.file("history.json"), writer: FileWriter(), reader: HistoryFile())
    }
}

protocol FileSnapshot: Sendable {
    func encoded() -> Data?
}

struct FileWriter {
    func write(_ snapshot: some FileSnapshot, to file: URL, now: Bool) {
        guard let data = snapshot.encoded() else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
    }
}

/// Address.swift names Search's own pages' scheme (see InternalPages.swift).
enum InternalPage { static let scheme = "search" }
