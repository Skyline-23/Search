import FolderSync
import Foundation

/// One Mac: what it has, what it last agreed, its own clock. A pass
/// reads the others' files from the folder and writes its own there,
/// through the same encode and decode the app uses.
package final class FolderPeer {
    private let device: String
    package var items: [String: String]
    package var base: [String: SyncEntry]?
    /// Seconds this Mac's clock is off by.
    package var skew: Double = 0
    private let scope: String
    private let folder: URL

    package init(_ device: String, _ items: [String: String] = [:], scope: String = "app", folder: URL) {
        self.device = device
        self.items = items
        self.scope = scope
        self.folder = folder.appendingPathComponent(scope, isDirectory: true)
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
    }

    package var file: URL { folder.appendingPathComponent(device + ".json") }

    @discardableResult
    package func pass(at now: Double, understood: (String, String) -> Bool = { _, _ in true }) -> [String: SyncEntry] {
        var theirs: [[String: SyncEntry]] = []
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent != file.lastPathComponent {
            guard let data = try? Data(contentsOf: url), let read = SyncMerge.decode(data, scope: scope),
                  read.device != device else { continue }
            theirs.append(read.items)
        }
        let merged = SyncMerge.pass(current: items, base: base, theirs: theirs, device: device,
                                    now: now + skew, understood: understood)
        items = SyncMerge.live(merged)
        base = merged
        let out = SyncFile(format: SyncMerge.format, device: device, name: device, scope: scope, written: now, items: merged)
        try? SyncMerge.encode(out)?.write(to: file, options: .atomic)
        return merged
    }
}

/// Every Mac passes until nothing changes: what they all end with.
package func settle(_ macs: [FolderPeer], from start: Double) {
    var now = start
    for _ in 0..<4 {
        for mac in macs {
            now += 1
            mac.pass(at: now)
        }
    }
}
