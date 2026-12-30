import CloudRecords
import Foundation

/// One destination and the same writer the application drains at quit.
/// System fields are archived bytes. Loading does not require CloudKit.
struct CloudLedgerFile: Sendable {
    let url: URL
    let writer: FileWriter

    func load() -> ICloudLedger? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ICloudLedger.self, from: data)
    }

    func save(_ ledger: ICloudLedger) {
        writer.writeJSON(ledger, to: url)
    }
}
