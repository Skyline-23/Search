import Foundation

/// ZIP extraction may wait for a child process. Keep it and ordinary file
/// reads off both the main actor and Swift's cooperative executor.
protocol ImportReading<Input, Output>: Sendable {
    associatedtype Input: Sendable
    associatedtype Output: Sendable

    func read(_ input: Input, control: ImportFile.Control) throws -> Output
}

struct ImportFileReader: ImportReading {
    func read(_ url: URL, control: ImportFile.Control) throws -> ImportFile.Found {
        try ImportFile.read(url, control: control)
    }
}

/// Imports run in different windows but must all be cancelled when this
/// application quits. A controller remains registered until its worker exits.
@MainActor
final class FileImports {
    private let reader: any ImportReading<URL, ImportFile.Found>
    private let archives: any ImportReading<SearchArchive.Request, SearchArchive?>
    private var active = [UUID: ImportFile.Control]()
    private(set) var isTerminating = false
    var isBusy: Bool { !active.isEmpty }

    init(reader: any ImportReading<URL, ImportFile.Found>,
         archives: any ImportReading<SearchArchive.Request, SearchArchive?>) {
        self.reader = reader
        self.archives = archives
    }

    func start(_ id: UUID, control: ImportFile.Control) -> Bool {
        guard !isTerminating, active[id] == nil else { return false }
        active[id] = control
        return true
    }

    func read(_ url: URL, for id: UUID) async throws -> ImportFile.Found {
        try await perform(url, using: reader, for: id)
    }

    func read(_ request: SearchArchive.Request, for id: UUID) async throws -> SearchArchive? {
        try await perform(request, using: archives, for: id)
    }

    private func perform<Input: Sendable, Output: Sendable>(_ input: Input, using reader: any ImportReading<Input, Output>,
                                        for id: UUID) async throws -> Output {
        guard let control = active[id] else { throw CancellationError() }
        let found: Output = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                DispatchQueue.global(qos: .userInitiated).async {
                    reply.resume(with: Result {
                        try control.checkCancellation()
                        return try reader.read(input, control: control)
                    })
                }
            }
        } onCancel: {
            control.cancel()
        }
        guard active[id] === control else { throw CancellationError() }
        try control.checkCancellation()
        return found
    }

    func finish(_ id: UUID) { active[id] = nil }

    func beginTermination() {
        isTerminating = true
        for control in active.values { control.cancel() }
    }
}
