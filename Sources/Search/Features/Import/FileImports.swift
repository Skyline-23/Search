import Foundation

/// Imports run in different windows but must all be cancelled when this
/// application quits. A controller remains registered until its worker exits.
@MainActor
final class FileImports {
    private var active = [UUID: ImportFile.Control]()
    private(set) var isTerminating = false
    var isBusy: Bool { !active.isEmpty }

    func start(_ id: UUID, control: ImportFile.Control) -> Bool {
        guard !isTerminating, active[id] == nil else { return false }
        active[id] = control
        return true
    }

    func finish(_ id: UUID) { active[id] = nil }

    func beginTermination() {
        isTerminating = true
        for control in active.values { control.cancel() }
    }
}
