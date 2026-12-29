import Foundation

extension Browser {
    func guess(using matches: AddressMatches? = nil) {
        typing.query.cancel()
        // ⌘K asks nobody (see askEngine, at the end).
        if summoning || typed.trimmingCharacters(in: .whitespaces).isEmpty {
            typing.suggester.stop()
            typing.engineWords = ("", [])
            // A field emptied starts again from the history as it is now.
            if siteChip == nil { typing.pastSearches = nil }
        }
        guard !summoning else {
            offers = openPages(matching: typed)
            // What Return does with words no open page answers to, as a row of
            // its own after the pages that do: a new tab, so the page ⌘K was
            // pressed over stays as it was (⌘L is the key for changing it).
            // Unsaid, Return took the address to that page.
            if let row = switcherFallback() { offers.append(row) }
            ending = nil
            // The most recent page is already chosen, so ⌘K then Return is the
            // whole gesture.
            picked = offers.isEmpty ? nil : 0
            return
        }

        // A site in the field: its search for what is typed after it, what
        // you searched it for before, and your engine's suggestions when the
        // site is your engine (see engineQuestion).
        if let site = siteChip {
            siteOffer = nil
            ending = nil
            picked = nil
            let words = typed.trimmingCharacters(in: .whitespaces)
            let search = site.url(for: words).map { [Suggestion(key: words, title: site.name, url: $0, kind: .search)] } ?? []
            offers = search + searchedOffers(for: words, on: site)
            if !words.isEmpty { askEngine() }
            return
        }

        guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else {
            offers = launching ? [.command(.openBlankTab)] : []
            if launching, prefs.recentInNewTab { offers += recentPlaces() }
            ending = nil
            picked = launching ? 0 : nil
            if launching { typing.pickedByTyping = true }
            siteOffer = nil
            return
        }
        // "red": Reddit's search, a Tab away.
        let site: SearchSite?
        if let matches {
            site = matches.site
        } else {
            site = prefs.searchesSites && !summoning
                ? SiteSearch.match(typed, learned: pageServices.learnedSites.suggestions(for: profileID), keywords: prefs.keywords) { [history] in
                    history.visits(to: $0.map(\.host))
                } : nil
        }
        if siteOffer != site { siteOffer = site }

        (offers, ending) = placeOffers(for: typed, using: matches)
        // The empty page of a pair is there to bring a page in, and its list
        // of open tabs goes once typing starts (SplitView's OpenTabs): the
        // open tabs that answer to what is typed come first, as in ⌘K, so
        // one past that list's six is a ↓ away rather than loaded again.
        // Only here: anywhere else ⌘K is the key for open pages.
        if let blank = active, blank.isBlank, let pair = split(for: blank) {
            let open = openPages(matching: typed).filter { offer in
                guard let id = offer.tab, let tab = tabs.first(where: { $0.id == id }) else { return false }
                return !pair.contains(id) && !tab.bench && tab.shy == blank.shy
            }
            // A page offered as open isn't offered again as a place to load,
            // which looks the same and would open it a second time.
            let shown = Set(open.map(\.url))
            offers = open + offers.filter { $0.tab != nil || !shown.contains($0.url) }
        }
        // A row that was picked stops being the right row the moment the
        // question changes.
        picked = nil
        if launching, prefs.arcTabPopup { offerTabs() }
        if prefs.returnTakesTop, picked == nil { pickTop() }
        askEngine()
    }

    /// Settings › Browsing › Return takes the top suggestion (#1556): the
    /// place on top of the list is picked as you type, as in Arc's command
    /// bar, so Return goes to the page you can see rather than searching
    /// for the words. The field keeps what was typed, and ↑ lets go of the
    /// row, as with ⌘T's open tabs. Only a place: a search on top is what
    /// Return does already, and a command on top keeps Return as it does
    /// everywhere. An address typed out goes where it says, and one the grey
    /// ending finishes goes where the field shows.
    private func pickTop() {
        guard offers.first?.canBePickedWhileTyping(typed, ending: ending) == true else { return }
        picked = 0
        typing.pickedByTyping = true
    }

    /// A row clicked in the list, taken directly rather than through the
    /// keyboard's selection. The pointer and the arrow keys are answering the
    /// same question but must not share an answer: a list that appears under a
    /// resting cursor would otherwise rewrite the field before you had moved.
    func take(_ offer: Suggestion) {
        typing.query.cancel()
        // ⌘K's own last row, chosen with the pointer: a new tab, as Return.
        let fromSwitcher = summoning && active?.isBlank == false
        summoning = false
        if case .command(let command) = offer.kind {
            command.run(on: self)
        } else if let id = offer.tab, let tab = tabs.first(where: { $0.id == id }) {
            // From the empty page of a pair, as Return takes it (submit):
            // that tab comes into the pair.
            if let blank = active, blank.isBlank, split(for: blank) != nil,
               tab.shy == blank.shy, split(for: tab)?.contains(blank.id) != true {
                fill(blank, with: tab)
            } else {
                select(tab, taking: true)
            }
        } else if let page = InternalPage(url: offer.url) {
            // Search's own page has a tab of its own, as with Return: the
            // empty tab ⌘K was raised over became it. ⌘T's field is done with
            // first, or its words were kept for the next one.
            launching = false
            show(page)
        } else {
            goFromField(to: offer.url, fromSwitcher: fromSwitcher, aside: false, front: false, typedAddress: false)
        }
        editing = false
        typed = ""
        picked = nil
    }

    /// A backspace means the ending was not wanted. Recomputing it on the very
    /// next keystroke is right; putting it back on this one is what makes a
    /// field impossible to shorten.
    func stopCompleting() {
        typing.query.resolve()
        ending = nil
    }

    /// Tab with a site offered: the site goes into the field as a chip, and
    /// what was typed to name it is let go. True when it did.
    func lockSiteOffer() -> Bool {
        typing.query.resolve()
        guard prefs.searchesSites, siteChip == nil, let site = siteOffer else { return false }
        siteOffer = nil
        typed = ""
        siteChip = site
        return true
    }

    /// The arrow keys walk the list, and walking off the top lets go of it.
    func walk(_ step: Int) {
        typing.query.resolve()
        guard !offers.isEmpty else { return }
        // A tab picked by what was typed, let go of: its address goes from
        // the grey ending too, so Return opens what was typed.
        if typing.pickedByTyping, picked == 0, step < 0 { ending = nil }
        switch picked {
        case nil:
            picked = step > 0 ? 0 : offers.count - 1
        case let here?:
            let next = here + step
            picked = (next < 0 || next >= offers.count) ? nil : next
        }
    }
}
