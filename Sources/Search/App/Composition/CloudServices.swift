import CloudRecords
import Combine
import Foundation
import SystemConfiguration

private struct CloudKitEngines: ICloudEngineFactory {
    func makeEngine(for owner: ICloudSync, state: Data?) -> any ICloudEngine {
        CloudKitEngine(owner: owner, state: state)
    }
}

private struct ThisComputer: SyncComputer {
    var fingerprint: String? { ThisMac.fingerprint }
    var name: String { (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac" }
}

private struct LocalBookmarkCopies: SyncBookmarkCopies {
    let backups: Backups

    /// One copy a day for bookmarks deleted one by one elsewhere, and one
    /// each time several go at once: with a copy for each, five deletions
    /// would push out the copy worth having.
    func keep(_ roots: [Bookmark], lost: Int) throws {
        if lost < 3, let last = backups.bookmarkCopies(of: "bookmarks.json").first,
           let when = try? last.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Date().timeIntervalSince(when) < 24 * 3600 { return }
        let data = try JSONEncoder().encode(roots)
        guard backups.keepBookmarks(data, list: "bookmarks.json") != nil else { throw BookmarkSync.Failure.backup }
    }
}

extension SyncEnvironment {
    static func application(backups: Backups, writer: FileWriter) -> Self {
        Self(root: backups.root, computer: ThisComputer(), copies: LocalBookmarkCopies(backups: backups), notifications: .default,
             ticks: Timer.publish(every: 30, tolerance: 5, on: .main, in: .default)
                .autoconnect().map { _ in () }.eraseToAnyPublisher(),
             folderWorker: FolderWorker(),
             ledgerFile: CloudLedgerFile(url: backups.root.appendingPathComponent("icloud.json"), writer: writer),
             cloudAvailable: !Store.testing && ICloudSync.entitled, engines: CloudKitEngines())
    }
}
