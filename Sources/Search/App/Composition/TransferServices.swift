import Foundation

/// Imports and exports outlive their window. Termination waits for writes
/// from this application only, including a write from a window just closed.
@MainActor
struct TransferServices {
    let records: ImportRecords
    let locations: ImportLocations
    let history: HistoryImport
    let imports: FileImports
    let exports: FileExports

    init(store: UserDefaults, locations: ImportLocations, history: HistoryImport = HistoryImport(worker: HistoryMergeWorker()),
         imports: FileImports, exports: FileExports) {
        self.locations = locations
        records = ImportRecords(store: store)
        self.history = history
        self.imports = imports
        self.exports = exports
    }
}
