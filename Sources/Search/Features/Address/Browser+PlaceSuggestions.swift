import Foundation

extension Browser {
    /// What an address field offers for what is typed in it, and the rest of
    /// the address it would complete to: ⌘L's field and the one in the tab
    /// ask the same question (#534).
    func placeOffers(for typed: String, using matches: AddressMatches? = nil) -> (offers: [Suggestion], ending: String?) {
        // Three places and, if it can't be a place, a search. No open pages:
        // ⌘K exists for those, and mixing them in here made the list long
        // enough that reading it cost more than typing the address would have.
        //
        // Your bookmarks first, by name or address, then where you have been
        // (idea 417): a bookmark is a place you chose to keep. One place of
        // history stays if it has one, the front door the field completes
        // towards, and a page that is both is one row, the bookmark's.
        let visited: [Suggestion]
        let kept: (found: [Suggestion], slips: [Suggestion])
        if let matches {
            visited = matches.visits.map(Suggestion.init)
            kept = (matches.found.map(Suggestion.init), matches.slips.map(Suggestion.init))
        } else {
            visited = history.suggestions(for: typed, limit: 3)
            kept = bookmarks.places(for: typed, limit: 3)
        }
        var list: [Suggestion] = []
        var seen = Set<String>()
        func add(_ place: Suggestion) {
            if list.count < 3, seen.insert(History.identity(for: place.url)).inserted { list.append(place) }
        }
        let front = visited.first.map { History.identity(for: $0.url) }
        if prefs.bookmarksAfterHistory {
            // Settings › The ⌘T field › Bookmarks after places you've been: the best
            // two places from History, then a matching bookmark, then the rest of
            // History. A page that is both is still the bookmark's one row.
            let marked = Dictionary(kept.found.map { (History.identity(for: $0.url), $0) }, uniquingKeysWith: { first, _ in first })
            visited.prefix(2).forEach { add(marked[History.identity(for: $0.url)] ?? $0) }
            kept.found.forEach(add)
            visited.dropFirst(2).forEach { add(marked[History.identity(for: $0.url)] ?? $0) }
        } else {
            for place in kept.found {
                if list.count == 2, let front, !seen.contains(front), History.identity(for: place.url) != front { break }
                add(place)
            }
            visited.forEach(add)
        }
        // A bookmark found only through a typo: under where you have been.
        kept.slips.forEach(add)
        // Tabs open on your other devices (Sync with iCloud), as Safari
        // shows iCloud Tabs: under your own places, a page here already
        // being the same row.
        for page in otherDevices.offers(for: typed) where seen.insert(History.identity(for: page.url)).inserted {
            list.append(page)
        }
        // Last in the list, and only when what was typed cannot be a place.
        if !typed.isEmpty, Address.url(from: typed) == nil {
            if let (keyword, rest) = Keyword.match(typed, in: prefs.keywords),
               let asked = Engine.url(for: rest, template: keyword.template) {
                list.append(Suggestion(key: typed, title: keyword.name, url: asked, kind: .search))
                // A shortcut is a site put in the field, typed out: what you
                // searched it for before, as under the site's chip.
                let site = SearchSite(name: keyword.name, host: keyword.name, template: keyword.template)
                let before = String(typed.prefix(while: { !$0.isWhitespace })) + " "
                list += searchedOffers(for: rest, on: site, typedBefore: before)
            } else if let asked = searchURL(for: typed) {
                list.append(
                    Suggestion(key: typed, title: prefs.engine.name(custom: prefs.customEngine), url: asked, kind: .search)
                )
            }
        }
        // First, not last: typing "settings" to reach Settings is the whole
        // point, and it would otherwise sit under a search for the word.
        let command = prefs.commandBar ? AddressCommand.matching(typed, in: self) : nil
        if let command { list.insert(.command(command), at: 0) }
        // A partial command goes last, so Return still does what it did.
        if prefs.commandBar, let near = AddressCommand.near(typed, in: self) { list.append(.command(near)) }
        // The menus' commands and Settings' pages, as Arc's Command Bar has
        // them: under the rest, never the row Return takes.
        if prefs.commandBar, !list.isEmpty { list += AddressCommand.listed(typed, in: self).map(Suggestion.command) }
        // An installed extension's button, to press from the field.
        if prefs.commandBar, !list.isEmpty { list += AddressCommand.extensions(typed, in: self).map(Suggestion.command) }
        // Neither a page already open nor a command has an address to
        // complete towards. And with a command on top, Return runs it: a
        // grey ending in the field ("history" finishing as history.com)
        // would promise a place Return doesn't go to.
        // Towards where you have been first, as before bookmarks were here,
        // then towards a bookmark.
        let places = list.filter { $0.kind != .open && $0.kind != .elsewhere && !$0.kind.isCommand }
        let ending = command != nil ? nil
            : history.completion(for: typed, among: places.filter { $0.kind != .bookmark } + places.filter { $0.kind == .bookmark })
        // Worked out from the addresses, before a search page's row is read
        // as the words it searched: the grey ending still finishes an address.
        return (readAsSearches(list, typed: typed), ending)
    }

    /// A page from history that is a search's results reads as the search
    /// it was, "naruto vs one piece" on Reddit, instead of its address
    /// (reddit.com/search/?q=naruto%20vs%20one%20piece): the words, the
    /// site's name, and the mark of a past search. It still goes to that
    /// page. One that is the search the field is already offering, your
    /// engine for exactly what was typed, isn't shown twice.
    private func readAsSearches(_ list: [Suggestion], typed: String) -> [Suggestion] {
        guard list.contains(where: { $0.kind == .visited }) else { return list }
        let engine = prefs.engine.template(custom: prefs.customEngine)
        let sites = [SearchSite(name: prefs.engine.name(custom: prefs.customEngine),
                                host: Engine.bareHost(of: engine) ?? "", template: engine)]
            + prefs.keywords.filter { Keyword.accepts($0.template) }.map {
                SearchSite(name: $0.name, host: $0.name, template: $0.template)
            }
            + SiteSearch.builtIn
            + (profileID == Profile.personalID ? SiteSearch.learned : [])
        let asked = typed.trimmingCharacters(in: .whitespaces).lowercased()
        var seen = Set<String>()
        return list.compactMap { place in
            guard place.kind == .visited,
                  let (site, words) = sites.lazy.compactMap({ site in
                      SiteSearch.words(in: place.url, searchedOn: site).map { (site, $0) }
                  }).first
            else { return place }
            if site.template == engine, words.lowercased() == asked { return nil }
            // "naruto+vs" and "naruto%20vs" are two pages but one search.
            guard seen.insert(site.template + " " + words.lowercased()).inserted else { return nil }
            return Suggestion(key: words, title: site.name, url: place.url, kind: .searched)
        }
    }

    /// ⌘K's last row: where what was typed goes when it isn't an open page.
    /// On a blank tab that tab takes it, as before; over a page, a new tab.
    func switcherFallback() -> Suggestion? {
        let words = typed.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty, let url = destination(for: words, site: siteChip) else { return nil }
        let isAddress = Address.file(from: words) ?? Address.url(from: words) != nil
        let here = active?.isBlank ?? true
        let title = isAddress
            ? (here ? "Open in this tab" : "Open in a new tab")
            : (here ? "Search in this tab" : "Search in a new tab")
        return Suggestion(key: words, title: title, url: url, kind: isAddress ? .known : .search)
    }

    /// A quiet line in ⌘K's list when it has no page to offer, so an empty
    /// switcher reads as an answer rather than as one still working.
    var switcherNote: String? {
        guard summoning, offers.isEmpty else { return nil }
        return typed.trimmingCharacters(in: .whitespaces).isEmpty ? "No other tabs open" : "No open tab matches"
    }

    /// ⌘T's floating field before anything is typed, with Recent places in
    /// the new tab on in Settings (off unless asked for): the last few places
    /// you went that aren't open in this window (⌘K is for those), so the
    /// likeliest new tab is an arrow key away. Only from this Mac's history,
    /// nothing asked of anybody, and nothing from a private tab, which keeps
    /// no history to offer. They follow the selected Open Blank Tab command.
    func recentPlaces() -> [Suggestion] {
        guard active?.shy != true else { return [] }
        let open = Set(tabs.compactMap { $0.address.map(History.identity(for:)) })
        return history.recent()
            .filter { !open.contains($0.key) }
            .prefix(3)
            .map { Suggestion(key: $0.address, title: $0.title, url: $0.url, kind: .visited) }
    }

    /// What is open, most recently looked at first, filtered by what has been
    /// typed. On an empty field this is the whole point of the summon: it is
    /// the tab strip, except you read it only when you ask for it. Not the
    /// tab in front, which ⌘K is pressed over — unless `front`: the address
    /// field raised from another app (Launcher.swift) is pressed over none.
    func openPages(matching typed: String, front: Bool = false) -> [Suggestion] {
        let needle = typed.trimmingCharacters(in: .whitespaces).lowercased()
        return tabs
            .filter { (front || $0.id != activeID) && !$0.isBlank && !hides($0) }
            .filter { tab in
                guard !needle.isEmpty else { return true }
                let address = tab.address.map { Address.pretty($0).lowercased() } ?? ""
                let raw = (tab.name ?? "").isEmpty ? tab.title.lowercased() : ""
                return tab.label.lowercased().contains(needle) || raw.contains(needle) || address.contains(needle)
            }
            .sorted { $0.touched > $1.touched }
            .prefix(needle.isEmpty ? 6 : 3)
            .compactMap { tab in
                guard let url = tab.address else { return nil }
                return Suggestion(
                    key: tab.label,
                    title: Address.pretty(url),
                    url: url,
                    kind: .open,
                    tab: tab.id
                )
            }
    }

    /// Whether taking this row goes to a tab already open, for the row to say.
    func switchesToTab(_ offer: Suggestion) -> Bool {
        guard !offer.kind.isCommand, let id = offer.tab, id != activeID,
              let tab = tabs.first(where: { $0.id == id }) else { return false }
        // A tab offered to an empty pane is brought into the pair instead.
        if let blank = active, blank.isBlank, split(for: blank) != nil,
           tab.shy == blank.shy, split(for: tab)?.contains(blank.id) != true { return false }
        return true
    }
}
