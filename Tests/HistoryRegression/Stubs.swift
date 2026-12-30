import Foundation

// The regression runner compiles History.swift outside the app target. These
// small stand-ins keep that compile honest while fixing storage to a fresh
// directory made by run.sh.
enum AddressCommand {
    case settings

    var title: String { "Settings" }
}

@MainActor
struct HistoryFixture {
    let file: URL

    init(_ name: String) {
        guard let root = ProcessInfo.processInfo.environment["SEARCH_HISTORY_TEST_ROOT"] else {
            fatalError("Run through Tests/HistoryRegression/run.sh to isolate history storage")
        }
        let folder = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(name, isDirectory: true)
        file = folder.appendingPathComponent("history.json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            fatalError("Could not prepare isolated history store: \(error)")
        }
    }

    func make() -> History {
        History(file: file, writer: FileWriter(), reader: HistoryFile())
    }

    func loaded() -> History {
        let history = make()
        history.settleLoad()
        return history
    }

    func savedFile() -> String {
        // Let the application's coalesced save reach this fixture's file.
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }
}

enum Store {
    static func quarantine(_ url: URL) {
        try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt"))
    }
}

// History schedules its saves itself. Keep this runner's isolated write
// synchronous so the fixture can inspect the bytes after that delay.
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
