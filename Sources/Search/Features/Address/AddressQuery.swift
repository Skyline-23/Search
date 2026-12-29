import Foundation

/// Each editor keeps one request. Typing supersedes pending work. Neither
/// a snapshot nor the task processing it should keep a window alive.
@MainActor
final class AddressQuery {
    private var pending: Task<Void, Never>?
    private var immediate: (() -> Void)?
    private var generation: UInt64 = 0

    deinit { pending?.cancel() }

    func cancel() {
        pending?.cancel()
        pending = nil
        immediate = nil
        generation &+= 1
    }

    /// A command can arrive in the event turn that changed the field.
    /// In that case answer just the last edit through the regular command
    /// path so Return, Tab and the arrows act on the same text as before.
    func resolve() {
        guard let reply = immediate else { return }
        cancel()
        reply()
    }

    @discardableResult
    func start(in browser: Browser, text: String, field: Bool = false,
               receive: @escaping @MainActor (AddressMatches?) -> Void) -> Task<Void, Never> {
        cancel()
        let request = generation
        let scope = Scope(browser)
        let worker = browser.typing.worker
        immediate = { [weak browser] in
            guard let browser, scope.contains(browser) else { return }
            receive(nil)
        }
        let task = Task { @MainActor [weak self, weak browser] in
            defer {
                if self?.generation == request {
                    self?.pending = nil
                    self?.immediate = nil
                }
            }
            while !Task.isCancelled {
                guard let input = browser?.addressInput(text, field: field, scope: scope),
                      let matches = await worker.matches(input), !Task.isCancelled,
                      let browser, self?.generation == request, scope.contains(browser) else { return }
                // Retry only for mutations inside this context, such as
                // deleting a visit, changing a shortcut or importing a folder.
                guard input.version == browser.history.listVersion, browser.bookmarks.isCurrent(input.bookmarks),
                      input.catalog == browser.addressCatalog(field: field), input.keywords == browser.prefs.keywords
                else { continue }
                if let index = matches.prepared { browser.bookmarks.remember(index, for: input.bookmarks) }
                if let past = matches.past { browser.typing.pastSearches = past }
                self?.immediate = nil
                receive(matches)
                return
            }
        }
        pending = task
        return task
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
        return SiteSearch.catalog(learnedToo: profileID == Profile.personalID, keywords: prefs.keywords)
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
