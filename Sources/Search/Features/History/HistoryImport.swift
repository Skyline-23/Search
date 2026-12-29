import Foundation
import HistorySearch

/// Only a value copy crosses to the worker. A test can hold one merge while
/// a new visit or a removal reaches the live profile.
protocol HistoryMerging: Sendable {
    func merge(_ places: ArraySlice<Chromium.Place>, into index: HistoryLedger,
               control: ImportFile.Control?) async -> HistoryLedger?
}

actor HistoryMergeWorker: HistoryMerging {
    func merge(_ places: ArraySlice<Chromium.Place>, into index: HistoryLedger,
               control: ImportFile.Control?) -> HistoryLedger? {
        var result = index
        for place in places {
            guard !Task.isCancelled, control?.isCancelled != true else { return nil }
            result.take(place.url, title: place.title, count: place.count, last: place.last)
        }
        return result
    }
}

/// Keep the existing file-import checkpoints. A normal browser import can
/// prepare the whole copy at once. Only a concurrent edit requires a retry,
/// and then smaller batches let a busy profile keep making progress.
struct HistoryImport: Sendable {
    let worker: any HistoryMerging

    @MainActor
    func apply(_ places: [Chromium.Place], to history: History, control: ImportFile.Control? = nil,
               progress: (Int) -> Void = { _ in }) async -> Int {
        guard !places.isEmpty else { return 0 }
        await history.finishLoading()
        var accepted = 0
        let checkpoint = 200
        var batch = control == nil ? places.count : checkpoint
        while accepted < places.count, !history.retired, !Task.isCancelled, control?.isCancelled != true {
            let end = min(accepted + batch, places.count)
            let version = history.listVersion
            guard let candidate = await worker.merge(places[accepted..<end], into: history.ledger, control: control),
                  !Task.isCancelled, control?.isCancelled != true, !history.retired else { break }
            guard history.publish(candidate, replacing: version) else {
                batch = max(1, min(checkpoint, batch / 2))
                continue
            }
            accepted = end
            progress(accepted)
            batch = min(checkpoint, batch * 2)
        }
        return accepted
    }
}
