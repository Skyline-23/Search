import BookmarkFormat
import Foundation

protocol BookmarkMerging: Sendable {
    func merge(roots: [Bookmark], incoming: [Bookmark], from name: String, top: String?,
               replacing: [UUID], control: ImportFile.Control?) async throws -> BookmarkMerge
}

actor BookmarkMergeWorker: BookmarkMerging {
    func merge(roots: [Bookmark], incoming: [Bookmark], from name: String, top: String?,
               replacing: [UUID], control: ImportFile.Control?) throws -> BookmarkMerge {
        try BookmarkMerge(existing: roots, incoming: incoming, from: name, top: top,
                          replacing: Set(replacing), trackingIDs: control == nil) {
            try Task.checkCancellation()
            try control?.checkCancellation()
        }
    }
}
