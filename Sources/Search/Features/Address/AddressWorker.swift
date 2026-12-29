import Foundation
import HistorySearch

/// A keypress captures values only. WebKit, the keychain and live stores
/// never cross into the worker, nor does the worker contact a search engine.
struct AddressInput: Sendable {
    let text: String
    let version: History.ListVersion
    let history: HistoryIndex
    let bookmarks: Bookmarks.SearchSnapshot
    let catalog: SiteSearch.Catalog?
    let keywords: [Keyword]
    let previous: PreviousSearches?
    let siteOnly: Bool

    struct PreviousSearches: Sendable {
        let site: SearchSite
        let snapshot: History.ListSnapshot

        func words() -> [String] {
            let host = site.host.split(separator: "/").first.map(String.init) ?? site.host
            return SiteSearch.pastSearches(on: site, in: snapshot.everything(matching: host))
        }
    }

    func rank(cancelled: () -> Bool) -> AddressMatches? {
        guard !cancelled() else { return nil }
        var result = AddressMatches()
        if let previous {
            result.past = (previous.site.template, version, previous.words())
        }
        guard !cancelled() else { return nil }
        if siteOnly { return result }

        result.site = catalog?.match(text) { [history] sites in
            history.visits(to: sites.map(\.host), cancelled: cancelled)
        }
        guard !cancelled() else { return nil }
        result.visits = history.suggestions(for: text, limit: 3, cancelled: cancelled)
        guard !cancelled() else { return nil }
        if text.trimmingCharacters(in: .whitespaces).lowercased().count >= 2 {
            guard let index = bookmarks.index(cancelled: cancelled) else { return nil }
            if bookmarks.prepared == nil { result.prepared = index }
            (result.found, result.slips) = index.matches(text, limit: 3, cancelled: cancelled)
        }
        return cancelled() ? nil : result
    }
}

struct AddressMatches: Sendable {
    var visits = [HistoryMatch]()
    var found = [BookmarkIndex.Page]()
    var slips = [BookmarkIndex.Page]()
    var site: SearchSite?
    var prepared: BookmarkIndex?
    var past: (template: String, version: History.ListVersion, words: [String])?
}

protocol AddressSearching: Sendable {
    func matches(_ input: AddressInput) async -> AddressMatches?
}

/// One worker per window. A superseded request yields at bounded intervals
/// while scanning so the next keystroke need not wait for the full tree.
actor AddressWorker: AddressSearching {
    func matches(_ input: AddressInput) -> AddressMatches? {
        input.rank { Task.isCancelled }
    }
}
