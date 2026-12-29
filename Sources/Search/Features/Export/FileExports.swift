import Foundation

/// A confirmed save belongs to the application even if its window closes.
/// Preserve the order of confirmations, including two saves to the same file
/// where only the first one needs to wait for a cold history store.
@MainActor
final class FileExports {
    enum Source {
        case bookmarks([Bookmark])
        case history([History])
        case spaces(SpacesExport.Bundle)

        fileprivate var name: String {
            switch self {
            case .bookmarks: "bookmarks"
            case .history: "history"
            case .spaces: "spaces"
            }
        }

        @MainActor fileprivate func snapshot() async throws -> ExportSnapshot {
            switch self {
            case .bookmarks(let roots): return .bookmarks(roots)
            case .spaces(let bundle): return .spaces(bundle)
            case .history(let stores):
                for store in stores { await store.finishLoading() }
                // Read all the stores in one turn, after the last suspension.
                // Removing a profile while the file was loading retires it.
                guard !stores.contains(where: \.retired) else { throw CocoaError(.fileNoSuchFile) }
                return .history(stores.map { $0.listSnapshot() })
            }
        }
    }

    private let writer: ExportWriter
    private var tail: Task<String, Never>?
    private(set) var pending = 0
    var isSaving: Bool { pending > 0 }

    init(write: @escaping ExportWriter.Write = { try $0.write(to: $1, options: .atomic) }) {
        writer = ExportWriter(write: write)
    }

    @discardableResult
    func save(_ source: Source, to file: URL,
              then report: @escaping @MainActor (String) -> Void = { _ in }) -> Task<String, Never> {
        pending += 1
        let task = Task { [previous = tail] in
            defer {
                pending -= 1
                if pending == 0 { tail = nil }
            }
            let message: String
            do {
                let contents = try await source.snapshot()
                _ = await previous?.value
                message = try await writer.save(contents, to: file)
            } catch {
                _ = await previous?.value
                message = "Couldn't save the \(source.name): \(error.localizedDescription)"
            }
            report(message)
            return message
        }
        tail = task
        return task
    }
}

private enum ExportSnapshot: Sendable {
    case bookmarks([Bookmark])
    case history([History.ListSnapshot])
    case spaces(SpacesExport.Bundle)

    func encode(for file: URL) throws -> (Data, String) {
        switch self {
        case .history(let stores):
            let pages = HistoryExport.entries(stores)
            let count = pages.count
            return (try HistoryExport.encoded(pages), count == 1 ? "1 page exported" : "\(count.formatted()) pages exported")
        case .bookmarks(let roots):
            let count = Bookmarks.count(roots)
            let data = Data(BookmarksFile.html(roots).utf8)
            return (data, count == 1 ? "1 bookmark exported" : "\(count.formatted()) bookmarks exported")
        case .spaces(let bundle):
            let data = file.pathExtension.lowercased() == "json"
                ? SpacesExport.json(bundle) : Data(SpacesExport.html(bundle).utf8)
            guard !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
            let count = bundle.profiles.reduce(0) { $0 + $1.spaces.count }
            return (data, count == 1 ? "1 space exported" : "\(count) spaces exported")
        }
    }
}

/// The blocking write runs on a serial queue, off both the main actor and
/// Swift's cooperative executor. Its inputs contain no live window or store.
struct ExportWriter: Sendable {
    typealias Write = @Sendable (Data, URL) throws -> Void
    private let queue = DispatchQueue(label: "Search.FileExports", qos: .userInitiated)
    let write: Write

    fileprivate func save(_ contents: ExportSnapshot, to file: URL) async throws -> String {
        try await withCheckedThrowingContinuation { reply in
            queue.async {
                reply.resume(with: Result {
                    let (data, message) = try contents.encode(for: file)
                    try write(data, file)
                    return message
                })
            }
        }
    }
}
