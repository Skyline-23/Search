import AppKit
import BookmarkFormat
import CloudKit

/// CKSyncEngine on the private database, handing everything to ICloudSync.
/// Made only by a build signed for iCloud, with the switch on; never in a
/// test run.
@MainActor
final class CloudKitEngine: ICloudEngine, CKSyncEngineDelegate {
    nonisolated static let zoneID = CKRecordZone.ID(zoneName: ICloudSync.zoneName, ownerName: CKCurrentUserDefaultName)

    private weak var owner: ICloudSync?
    private let container: CKContainer
    private var engine: CKSyncEngine!

    // The previous engine can still be finishing a send after a restart.
    // Check the binding on the same actor that will consume the event.
    private var activeOwner: ICloudSync? {
        guard let owner, owner.engine === self else { return nil }
        return owner
    }

    init(owner: ICloudSync, state: Data?) {
        self.owner = owner
        container = CKContainer(identifier: ICloudSync.containerID)
        let serialization = state.flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        var config = CKSyncEngine.Configuration(database: container.privateCloudDatabase,
                                                stateSerialization: serialization, delegate: self)
        config.automaticallySync = true
        engine = CKSyncEngine(config)
        if serialization == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudKitEngine.zoneID))])
        }
        // CloudKit's pushes, so a change elsewhere arrives without waiting.
        NSApp.registerForRemoteNotifications()
    }

    nonisolated private static func id(_ key: String) -> CKRecord.ID { CKRecord.ID(recordName: key, zoneID: zoneID) }

    func save(_ keys: [String]) {
        engine.state.add(pendingRecordZoneChanges: keys.map { .saveRecord(CloudKitEngine.id($0)) })
    }

    func delete(_ keys: [String]) {
        engine.state.add(pendingRecordZoneChanges: keys.map { .deleteRecord(CloudKitEngine.id($0)) })
    }

    func fetch() async throws { try await engine.fetchChanges() }

    func send() async throws { try await engine.sendChanges() }

    func eraseZone() async throws {
        engine.state.add(pendingDatabaseChanges: [.deleteZone(CloudKitEngine.zoneID)])
        try await engine.sendChanges()
    }

    func account() async -> ICloudSync.Account {
        let status = try? await container.accountStatus()
        // An iCloud account on this Mac at all: "no account" for Search's
        // container then means iCloud is off for Search.
        let signedIn = status == .noAccount && FileManager.default.ubiquityIdentityToken != nil
        return ICloudSync.account(status, signedInToICloud: signedIn)
    }

    func unsent() -> Set<String> {
        Set(engine.state.pendingRecordZoneChanges.compactMap {
            if case .saveRecord(let id) = $0 { return id.recordName }
            return nil
        })
    }

    func close() { owner = nil }

    // MARK: records

    nonisolated private static func fields(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    nonisolated private static func record(fields: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: fields) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    /// When the server last had the record these fields are from saved.
    nonisolated static func modified(_ fields: Data) -> Date? { record(fields: fields)?.modificationDate }

    /// By the server's own clock, which the fields carry.
    nonisolated static func isOlder(_ fields: Data, than known: Data?) -> Bool {
        guard let known = known.flatMap({ record(fields: $0) })?.modificationDate,
              let came = record(fields: fields)?.modificationDate else { return false }
        return came < known
    }

    nonisolated private static func contents(_ record: CKRecord) -> (data: Data, at: Date)? {
        guard let data = record.encryptedValues["data"] as? Data else { return nil }
        return (data, record["at"] as? Date ?? record.modificationDate ?? .distantPast)
    }

    // MARK: CKSyncEngineDelegate

    private enum Recovery: Sendable {
        case conflict(String, Data?, Date, Data)
        case zoneGone
        case unknown(String)
    }

    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            let data = try? JSONEncoder().encode(update.stateSerialization)
            await MainActor.run { activeOwner?.engineState(data) }
        case .accountChange(let change):
            let now: ICloudSync.Account
            switch change.changeType {
            case .signIn: now = .signedIn
            case .signOut, .switchAccounts: now = .signedOut
            @unknown default: now = .unknown
            }
            let switched: Bool
            if case .switchAccounts = change.changeType { switched = true } else { switched = false }
            await MainActor.run {
                guard let owner = activeOwner else { return }
                owner.accountChanged(now)
                if switched { owner.accountChanged(.signedIn) }
            }
        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == CloudKitEngine.zoneID }) {
                await MainActor.run { activeOwner?.zoneGone() }
            }
        case .fetchedRecordZoneChanges(let changes):
            let arrivals = changes.modifications.compactMap { modification -> (String, Data, Date, Data)? in
                let record = modification.record
                guard let found = CloudKitEngine.contents(record) else {
                    let key = record.recordID.recordName
                    guard BookmarkFormat.bookmarksPart(key) != nil else { return nil }
                    return (key, Data(), .distantPast, CloudKitEngine.fields(of: record))
                }
                return (record.recordID.recordName, found.data, found.at, CloudKitEngine.fields(of: record))
            }
            let gone = changes.deletions.map(\.recordID.recordName)
            await MainActor.run {
                guard let owner = activeOwner else { return }
                owner.fetched(arrivals, gone: gone)
                owner.synced()
            }
        case .sentRecordZoneChanges(let changes):
            let saved = changes.savedRecords.map {
                ($0.recordID.recordName, CloudKitEngine.fields(of: $0), $0.encryptedValues["data"] as? Data)
            }
            let deleted = changes.deletedRecordIDs.map(\.recordName)
            var problems: [(key: String, line: String)] = []
            var actions: [Recovery] = []
            var bookmarkConflicts: [(String, Data, Date, Data)] = []
            for failure in changes.failedRecordSaves {
                let key = failure.record.recordID.recordName
                switch failure.error.code {
                case .serverRecordChanged:
                    if let theirs = failure.error.serverRecord {
                        let found = CloudKitEngine.contents(theirs)
                        let fields = CloudKitEngine.fields(of: theirs)
                        if BookmarkFormat.bookmarksPart(key) != nil, let found {
                            bookmarkConflicts.append((key, found.data, found.at, fields))
                            continue
                        }
                        actions.append(.conflict(key, found?.data, found?.at ?? .distantPast, fields))
                    }
                case .zoneNotFound:
                    // Deleted while this Mac had something to send: it
                    // turns off, and the zone isn't made again (SYNC.md).
                    actions.append(.zoneGone)
                case .unknownItem:
                    actions.append(.unknown(key))
                default:
                    // Anything the engine won't try again says so under
                    // the switch, with which record (idea 1423).
                    if let line = ICloudSync.upload(key, failed: failure.error) { problems.append((key, line)) }
                }
            }
            for (id, error) in changes.failedRecordDeletes where error.code != .unknownItem && error.code != .zoneNotFound {
                if let line = ICloudSync.upload(id.recordName, failed: error) { problems.append((id.recordName, line)) }
            }
            await MainActor.run { [actions, problems, bookmarkConflicts] in
                guard let owner = activeOwner else { return }
                for (key, fields, data) in saved { owner.saved(key, fields: fields, data: data) }
                if !deleted.isEmpty { owner.deletedBookmarks(deleted) }
                if !bookmarkConflicts.isEmpty { owner.fetched(bookmarkConflicts, gone: []) }
                for action in actions {
                    switch action {
                    case let .conflict(key, data, date, fields):
                        owner.conflict(key, serverData: data, serverAt: date, fields: fields)
                    case .zoneGone:
                        owner.zoneGone()
                        return
                    case .unknown(let key):
                        owner.forgetFields(key)
                    }
                }
                if let problem = problems.first { owner.failed(problem.line, problems.map(\.key)) } else if !saved.isEmpty { owner.sent() }
            }
        default:
            break
        }
    }

    nonisolated func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                   syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { [weak self] id in
            guard let self else { return nil }
            guard let out = await MainActor.run(body: { self.activeOwner?.outgoing(id.recordName) }) else {
                // Nothing to send for it any more.
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
                return nil
            }
            let record = out.fields.flatMap { CloudKitEngine.record(fields: $0) }
                ?? CKRecord(recordType: ICloudSync.recordType, recordID: id)
            record.encryptedValues["data"] = out.data as NSData
            record["at"] = out.at as NSDate
            return record
        }
    }
}
