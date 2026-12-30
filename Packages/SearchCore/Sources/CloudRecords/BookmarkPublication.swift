import SyncModels
import BookmarkFormat
import Foundation

/// The complete inputs to a bookmark offer. No engine, store or UI object
/// crosses the actor boundary. Only bookmark records are retained.
public struct BookmarkPublication: Equatable, Sendable {
    /// Only these fields belong to this version of BookmarkNode. SyncRecord
    /// carries any others forward, including those written by a newer peer.
    public static let fields: Set<String> = ["id", "title", "url", "children"]
    public let roots: [BookmarkNode]
    public let records: [String: Data]

    public init(roots: [BookmarkNode], records: [String: Data]) {
        self.roots = roots
        self.records = records
    }

    /// An empty result means no change. Deleting the last bookmark still
    /// produces an actual record containing the empty JSON array.
    public func parts() -> [Data] {
        let kept = BookmarkFormat.bookmarksParts(in: records)
        let last = BookmarkFormat.joinBookmarks(kept.map(\.data))
        // Cut again if a part is missing, even when the remaining parts
        // happen to describe the local tree.
        guard let whole = SyncRecord.outgoing(roots, over: last, shape: .bookmarks, fields: Self.fields),
              whole != last.flatMap(SyncRecord.canonical) || !BookmarkSync.whole(records),
              !BookmarkSync.says(records, roots) else { return [] }
        return BookmarkFormat.splitBookmarks(whole)
    }
}

public protocol BookmarkPreparing: Sendable {
    func prepare(_ input: BookmarkPublication) async -> [Data]
}

/// Serialize large JSON jobs per sync owner. A superseded job that hasn't
/// started yet should never spend time encoding a stale tree.
public actor BookmarkWorker: BookmarkPreparing {
    public init() {}

    public func prepare(_ input: BookmarkPublication) -> [Data] {
        guard !Task.isCancelled else { return [] }
        return input.parts()
    }
}
