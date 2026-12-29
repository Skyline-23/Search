import SyncModels
import BookmarkFormat
import Foundation

/// The complete inputs to a bookmark offer. No engine, store or UI object
/// crosses the actor boundary. Only bookmark records are retained.
struct BookmarkPublication: Equatable, Sendable {
    let roots: [Bookmark]
    let records: [String: Data]

    /// An empty result means no change. Deleting the last bookmark still
    /// produces an actual record containing the empty JSON array.
    func parts() -> [Data] {
        let kept = BookmarkFormat.bookmarksParts(in: records)
        let last = BookmarkFormat.joinBookmarks(kept.map(\.data))
        // Cut again if a part is missing, even when the remaining parts
        // happen to describe the local tree.
        guard let whole = ICloudMerge.outgoing(roots, over: last, shape: .bookmarks),
              whole != last.flatMap(SyncRecord.canonical) || !BookmarkSync.whole(records),
              !BookmarkSync.says(records, roots) else { return [] }
        return BookmarkFormat.splitBookmarks(whole)
    }
}

protocol BookmarkPreparing: Sendable {
    func prepare(_ input: BookmarkPublication) async -> [Data]
}

/// Serialize large JSON jobs per sync owner. A superseded job that hasn't
/// started yet should never spend time encoding a stale tree.
actor BookmarkWorker: BookmarkPreparing {
    func prepare(_ input: BookmarkPublication) -> [Data] {
        guard !Task.isCancelled else { return [] }
        return input.parts()
    }
}
