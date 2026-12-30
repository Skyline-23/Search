import FolderSync
import Foundation

/// Every input is a value. Nothing on the worker can publish into the
/// current profile or write a file before the application checks ownership.
struct FolderPass: Sendable {
    enum Local: Equatable, Sendable {
        case settings([String: String])
        case profile(FolderProfile)
    }

    struct Plan: Sendable {
        let changes: Local?
        let writes: FolderWrites
    }

    let local: Local
    let records: FolderRecords
    let scope: String
    let device: String
    let name: String
    let now: Double

    func prepare() -> Plan {
        let current: [String: String]
        switch local {
        case .settings(let values):
            current = values
        case .profile(let profile):
            current = profile.items(base: SyncMerge.live(records.state ?? [:]))
        }
        let (live, writes) = records.prepare(current: current, scope: scope, device: device, name: name,
                                              now: now, understood: SyncItems.understood)
        let changes: Local?
        switch local {
        case .settings:
            // A remembered value can be owed even when the effective
            // default already matches the last agreement.
            changes = .settings(live)
        case .profile(let profile):
            changes = live == current ? nil : .profile(profile.applying(live))
        }
        return Plan(changes: changes, writes: writes)
    }
}

protocol FolderPreparing: Sendable {
    func prepare(_ pass: FolderPass) async -> FolderPass.Plan
}

actor FolderWorker: FolderPreparing {
    func prepare(_ pass: FolderPass) -> FolderPass.Plan { pass.prepare() }
}
