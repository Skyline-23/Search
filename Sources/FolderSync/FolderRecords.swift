import Foundation

/// A single read of one scope, including the last file this device
/// published. No file or live model is touched while preparing the merge.
package struct FolderRecords: Sendable {
    package var state: [String: SyncEntry]?
    package var peers: [[String: SyncEntry]] = []
    package var published: SyncFile?

    package init() {}

    /// Both files come from the same decision. On an unchanged pass a
    /// missing device file can be restored without rewriting the agreement.
    package func prepare(current: [String: String], scope: String, device: String, name: String, now: Double,
                         understood: (String, String) -> Bool) -> (live: [String: String], writes: FolderWrites) {
        let merged = SyncMerge.pass(current: current, base: state, theirs: peers, device: device,
                                    now: now, understood: understood)
        let agreement = merged == (state ?? [:]) ? nil : (try? JSONEncoder().encode(merged))
        var outgoing: Data?
        if published?.items != merged || published?.name != name {
            let file = SyncFile(format: SyncMerge.format, device: device, name: name, scope: scope,
                                written: now, items: merged)
            outgoing = SyncMerge.encode(file)
        }
        return (SyncMerge.live(merged), FolderWrites(agreement: agreement, outgoing: outgoing))
    }
}

package struct FolderWrites: Sendable {
    package let agreement: Data?
    package let outgoing: Data?

    package var isEmpty: Bool { agreement == nil && outgoing == nil }
}
