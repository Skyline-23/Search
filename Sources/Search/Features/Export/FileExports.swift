import Combine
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
        case settings(SettingsTransfer)

        fileprivate var descriptionForFailure: String {
            switch self {
            case .bookmarks: "the bookmarks"
            case .history: "the history"
            case .spaces: "the spaces"
            case .settings: "settings"
            }
        }

        @MainActor fileprivate func snapshot() async throws -> ExportSnapshot {
            switch self {
            case .bookmarks(let roots): return .bookmarks(roots)
            case .spaces(let bundle): return .spaces(bundle)
            case .settings(let settings): return .settings(settings)
            case .history(let stores):
                for store in stores { await store.finishLoading() }
                // Read all the stores in one turn, after the last suspension.
                // Removing a profile while the file was loading retires it.
                guard !stores.contains(where: \.retired) else { throw CocoaError(.fileNoSuchFile) }
                return .history(stores.map { $0.listSnapshot() })
            }
        }
    }

    struct Receipt {
        /// A failed save must not offer to reveal a previous file at this path.
        let file: URL?
        let message: String
    }

    /// The window owns the subscription. A confirmed write may outlive
    /// that subscription without announcing its file in another window.
    final class Reports {
        fileprivate let events = PassthroughSubject<Receipt, Never>()
        var finished: AnyPublisher<Receipt, Never> { events.eraseToAnyPublisher() }
    }

    private let writer: ExportWriter
    private var tail: Task<String, Never>?
    private(set) var pending = 0
    var isSaving: Bool { pending > 0 }

    init(destination: any ExportDestination = AtomicExportDestination()) {
        writer = ExportWriter(destination: destination)
    }

    @discardableResult
    func save(_ source: Source, to file: URL, reportingTo reports: Reports? = nil) -> Task<String, Never> {
        pending += 1
        let task = Task { [previous = tail] in
            defer {
                pending -= 1
                if pending == 0 { tail = nil }
            }
            let receipt: Receipt
            do {
                let contents = try await source.snapshot()
                _ = await previous?.value
                let message = try await writer.save(contents, to: file)
                receipt = Receipt(file: file, message: message)
            } catch {
                _ = await previous?.value
                receipt = Receipt(file: nil, message: "Couldn't save \(source.descriptionForFailure): \(error.localizedDescription)")
            }
            reports?.events.send(receipt)
            return receipt.message
        }
        tail = task
        return task
    }
}

extension Browser {
    func export(_ source: FileExports.Source, to file: URL) {
        fileTransfers.exports.save(source, to: file, reportingTo: exportReports)
    }

    /// Constructed only once, on this window's first confirmed export.
    func makeExportReports() -> FileExports.Reports {
        let reports = FileExports.Reports()
        reports.finished.sink { [weak self] receipt in
            guard let self, !self.retired else { return }
            self.announce(receipt.message, file: receipt.file)
        }.store(in: &bag)
        return reports
    }
}

protocol ExportDestination: Sendable {
    func write(_ data: Data, to file: URL) throws
}

private struct AtomicExportDestination: ExportDestination {
    func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
    }
}

private enum ExportSnapshot: Sendable {
    case bookmarks([Bookmark])
    case history([History.ListSnapshot])
    case spaces(SpacesExport.Bundle)
    case settings(SettingsTransfer)

    func encode(for file: URL) throws -> (Data, String) {
        switch self {
        case .settings(let settings):
            return (try settings.encoded(), "Settings exported")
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
    private let queue = DispatchQueue(label: "Search.FileExports", qos: .userInitiated)
    let destination: any ExportDestination

    fileprivate func save(_ contents: ExportSnapshot, to file: URL) async throws -> String {
        try await withCheckedThrowingContinuation { reply in
            queue.async {
                reply.resume(with: Result {
                    let (data, message) = try contents.encode(for: file)
                    try destination.write(data, to: file)
                    return message
                })
            }
        }
    }
}
