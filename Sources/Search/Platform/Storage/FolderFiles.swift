import EventDelivery
import FolderSync
import Foundation

/// A pair of paths for a single device and scope. The private agreement
/// lives in application support and only the device file is shared.
struct FolderFiles: Sendable {
    let root: URL
    let stateURL: URL
    let scope: String
    let device: String

    var folder: URL { root.appendingPathComponent(scope, isDirectory: true) }
    var own: URL { folder.appendingPathComponent(device + ".json") }

    enum Failure: Error {
        case detached
        case unavailable
    }

    struct Read: Sendable {
        var records = FolderRecords()
        var names: [String] = []
        var events: DirectoryEvents?
    }

    func read(observe: Bool) -> Result<Read, Failure> {
        let files = FileManager.default
        // A disconnected drive is never an empty profile. Do this check
        // on the same worker as the read, including for a mounted share.
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: root.deletingLastPathComponent().path, isDirectory: &isFolder),
              isFolder.boolValue else { return .failure(.detached) }
        let folder = self.folder
        let own = self.own
        var out = Read()
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return .failure(.unavailable)
        }
        if observe { out.events = DirectoryEvents(at: folder) }
        out.records.state = (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode([String: SyncEntry].self, from: $0) }
        for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let name = url.lastPathComponent
            // iCloud Drive keeps a file it has let go of as ".<name>.icloud",
            // or as a file with nothing in it yet: asked for, it is there
            // for a later pass. Read now, the read would wait for it.
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                try? files.startDownloadingUbiquitousItem(at: url)
                continue
            }
            guard name.hasSuffix(".json"), url != own else { continue }
            if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
               status != .current {
                try? files.startDownloadingUbiquitousItem(at: url)
                continue
            }
            guard let data = try? Data(contentsOf: url), data.count < 32 << 20,
                  let file = SyncMerge.decode(data, scope: scope), file.device != device
            else { continue }
            out.records.peers.append(file.items)
            out.names.append(file.name ?? "Another Mac")
        }
        out.records.published = (try? Data(contentsOf: own)).flatMap { SyncMerge.decode($0, scope: scope) }
        return .success(out)
    }

    /// Report what actually reached disk so cancellation never removes
    /// another Mac's file or an unchanged agreement.
    struct Receipt: Sendable {
        var agreement = false
        var outgoing = false
        var failed = false
    }

    func write(_ data: FolderWrites) -> Receipt {
        var receipt = Receipt()
        do {
            if let agreement = data.agreement {
                try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try agreement.write(to: stateURL, options: .atomic)
                receipt.agreement = true
            }
            if let outgoing = data.outgoing {
                try outgoing.write(to: own, options: .atomic)
                receipt.outgoing = true
            }
        } catch {
            receipt.failed = true
        }
        return receipt
    }

    func discard(_ receipt: Receipt) {
        if receipt.agreement { try? FileManager.default.removeItem(at: stateURL) }
        if receipt.outgoing { try? FileManager.default.removeItem(at: own) }
    }
}
