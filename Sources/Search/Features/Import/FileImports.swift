import Foundation

/// ZIP extraction may wait for a child process. Keep it and ordinary file
/// reads off both the main actor and Swift's cooperative executor.
protocol ImportReading: Sendable {
    func read(_ url: URL, control: ImportFile.Control) throws -> ImportFile.Found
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
    private let reader: any ImportReading
    private var active = [UUID: ImportFile.Control]()
    private(set) var isTerminating = false
    var isBusy: Bool { !active.isEmpty }

    init(reader: any ImportReading) { self.reader = reader }

    func start(_ id: UUID, control: ImportFile.Control) -> Bool {
        guard !isTerminating, active[id] == nil else { return false }
        active[id] = control
        return true
    }

    func read(_ url: URL, for id: UUID) async throws -> ImportFile.Found {
        guard let control = active[id] else { throw CancellationError() }
        let reader = reader
        let found: ImportFile.Found = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                DispatchQueue.global(qos: .userInitiated).async {
                    reply.resume(with: Result {
                        try control.checkCancellation()
                        return try reader.read(url, control: control)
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
