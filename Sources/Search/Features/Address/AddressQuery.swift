import Combine
import Foundation

/// Each editor keeps one request. Typing supersedes pending work. Neither
/// a snapshot nor the task processing it should keep a window alive.
@MainActor
final class AddressQuery {
    struct Request {
        let matches: AnyPublisher<AddressMatches?, Never>
        let task: Task<Void, Never>
    }

    private struct Pending {
        weak var browser: Browser?
        let scope: Scope
        let answers: PassthroughSubject<AddressMatches?, Never>
        let task: Task<Void, Never>
    }

    private var pending: Pending?

    deinit {
        pending?.task.cancel()
        pending?.answers.send(completion: .finished)
    }

    func cancel() {
        guard let previous = pending else { return }
        pending = nil
        previous.task.cancel()
        previous.answers.send(completion: .finished)
    }

    /// Return, Tab or an arrow can arrive in the same turn as an edit.
    /// Only the current editor may request the synchronous fallback (nil).
    /// Cancellation on its own finishes the stream without any value.
    func resolve() {
        guard let current = pending else { return }
        pending = nil
        current.task.cancel()
        if let browser = current.browser, current.scope.contains(browser) {
            current.answers.send(nil)
        }
        current.answers.send(completion: .finished)
    }

    /// The caller subscribes on the main actor before the task can run.
    /// Each edit owns one stream, so a stale result cannot reach a new sink.
    func start(in browser: Browser, text: String, field: Bool = false) -> Request {
        cancel()
        let answers = PassthroughSubject<AddressMatches?, Never>()
        let scope = Scope(browser)
        let worker = browser.typing.worker
        let task = Task { @MainActor [weak self, weak browser] in
            defer {
                if self?.pending?.answers === answers {
                    self?.pending = nil
                    answers.send(completion: .finished)
                }
            }
            while !Task.isCancelled {
                guard let input = browser?.addressInput(text, field: field, scope: scope),
                      let matches = await worker.matches(input), !Task.isCancelled,
                      let browser, self?.pending?.answers === answers, scope.contains(browser) else { return }
                // Retry only for mutations inside this context, such as
                // deleting a visit, changing a shortcut or importing a folder.
                guard input.version == browser.history.listVersion, browser.bookmarks.isCurrent(input.bookmarks),
                      input.catalog == browser.addressCatalog(field: field), input.keywords == browser.prefs.keywords
                else { continue }
                if let index = matches.prepared { browser.bookmarks.remember(index, for: input.bookmarks) }
                if let past = matches.past { browser.typing.pastSearches = past }
                // Applying matches can start another query synchronously.
                self?.pending = nil
                answers.send(matches)
                answers.send(completion: .finished)
                return
            }
        }
        pending = Pending(browser: browser, scope: scope, answers: answers, task: task)
        return Request(matches: answers.eraseToAnyPublisher(), task: task)
    }

    fileprivate struct Scope: Equatable {
        let space: UUID
        let store: ObjectIdentifier
        let tab: Tab.ID?
        let privateTab: Bool
        let editingTab: Tab.ID?
        let chip: SearchSite?
        let launching: Bool
        let summoning: Bool

        @MainActor init(_ browser: Browser) {
            space = browser.spaceID
            store = ObjectIdentifier(browser.history)
            tab = browser.activeID
            privateTab = browser.active?.shy == true
            editingTab = browser.editingTab
            chip = browser.siteChip
            launching = browser.launching
            summoning = browser.summoning
        }

        @MainActor func contains(_ browser: Browser) -> Bool {
            !browser.retired && !browser.bookmarks.retired && !browser.history.retired && self == Scope(browser)
        }
    }
}

extension Browser {
    fileprivate func addressCatalog(field: Bool) -> SiteSearch.Catalog? {
        guard field, siteChip == nil, prefs.searchesSites else { return nil }
        return SiteSearch.catalog(learned: pageServices.learnedSites.suggestions(for: profileID), keywords: prefs.keywords)
    }

    fileprivate func addressInput(_ text: String, field: Bool, scope: AddressQuery.Scope) -> AddressInput? {
        guard scope.contains(self) else { return nil }
        let store = history
        let chip = field ? siteChip : nil
        var previous: AddressInput.PreviousSearches?
        if !scope.privateTab {
            let site = chip ?? Keyword.match(text, in: prefs.keywords).map { shortcut, _ in
                SearchSite(name: shortcut.name, host: shortcut.name, template: shortcut.template)
            }
            if let site, typing.pastSearches?.template != site.template || typing.pastSearches?.version != store.listVersion {
                previous = .init(site: site, snapshot: store.listSnapshot())
            }
        }
        return AddressInput(text: text, version: store.listVersion, history: store.searchIndex(),
                            bookmarks: bookmarks.searchSnapshot(), catalog: addressCatalog(field: field),
                            keywords: prefs.keywords, previous: previous, siteOnly: chip != nil)
    }
}
