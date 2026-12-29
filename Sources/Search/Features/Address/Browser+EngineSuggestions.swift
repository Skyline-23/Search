import Foundation

extension Browser {
    /// The question this field may ask the engine, or nil when it may not:
    /// the switch off, a private tab, ⌘K, a site or a shortcut in charge,
    /// or words that look like anything but a search.
    func engineQuestion(for typed: String) -> URL? {
        guard prefs.engineSuggests, !summoning, active?.shy != true,
              EngineSuggest.sendable(typed)
        else { return nil }
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let site = siteChip {
            // A site in the field is asked only when it is your engine: the
            // switch says your engine, so words typed to Reddit never go to
            // Google, nor words typed to Google when DuckDuckGo is yours.
            guard Engine.bareHost(of: prefs.engine.template(custom: prefs.customEngine)) == site.host else { return nil }
        } else if Keyword.match(typed, in: prefs.keywords) != nil {
            return nil
        }
        return EngineSuggest.url(for: words, engine: prefs.engine, custom: prefs.customSuggest,
                                 test: EngineSuggest.testEndpoint(in: defaults))
    }

    /// Where a suggestion taken from the list goes: the site in the field,
    /// or the engine.
    private func suggestionURL(for words: String) -> URL? {
        if let site = siteChip { return site.url(for: words) }
        return searchURL(for: words)
    }

    /// Rows for what a site was searched for before: the last few before a
    /// word is typed, then those the words begin. `typedBefore` is what
    /// stands before the words in the field ("yt " for a shortcut), so a row
    /// walked to puts back the whole of what would be typed.
    func searchedOffers(for words: String, on site: SearchSite, typedBefore: String = "") -> [Suggestion] {
        let needle = words.lowercased()
        let past = searchedBefore(on: site).filter { $0.lowercased().hasPrefix(needle) && $0.lowercased() != needle }
        return past.prefix(words.isEmpty ? 5 : 3).compactMap { word in
            site.url(for: word).map { Suggestion(key: typedBefore + word, title: "", url: $0, kind: .searched) }
        }
    }

    /// What the site in the field was searched for before, newest first:
    /// read from the history once when the site goes in, not at every key.
    /// Shortcuts on the same host can have different search templates.
    /// Never in a private tab, whose field says nothing of where you have been.
    private func searchedBefore(on site: SearchSite) -> [String] {
        guard active?.shy != true else { return [] }
        let version = history.listVersion
        if let pastSearches = typing.pastSearches, pastSearches.template == site.template,
           pastSearches.version == version {
            return pastSearches.words
        }
        let host = site.host.split(separator: "/").first.map(String.init) ?? site.host
        let words = SiteSearch.pastSearches(on: site, in: history.everything(matching: host))
        typing.pastSearches = (site.template, version, words)
        return words
    }

    func askEngine() {
        guard let question = engineQuestion(for: typed) else {
            typing.suggester.stop()
            typing.engineWords = ("", [])
            return
        }
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        // Until the answer: last time's words that still begin with these.
        let lower = words.lowercased()
        let places = Set(offers.map { $0.key.lowercased() })
        let still = typing.engineWords.words.filter {
            $0.lowercased().hasPrefix(lower) && $0.lowercased() != lower && !places.contains($0.lowercased())
        }
        if !still.isEmpty { offers += engineOffers(still) }
        let replies = typing.suggester.ask(question, words: words, profile: profileID, proxy: pageServices.proxy)
        typing.engineAnswer = replies.sink { [weak self] answer in
            guard let self else { return }
            // Typed on since, or the field gone: nothing to answer.
            guard self.typed.trimmingCharacters(in: .whitespacesAndNewlines) == words,
                  self.fieldShowing, self.engineQuestion(for: self.typed) != nil
            else { return }
            let mine = self.offers.filter { $0.kind != .suggested }
            // A row of the engine's that the arrow keys are on stays put.
            if let picked = self.picked, picked >= mine.count { return }
            self.typing.engineWords = (words, answer)
            let places = Set(mine.map { $0.key.lowercased() })
            self.offers = mine + self.engineOffers(answer.filter { !places.contains($0.lowercased()) })
        }
    }

    private func engineOffers(_ words: [String]) -> [Suggestion] {
        words.prefix(EngineSuggest.most).compactMap { word in
            suggestionURL(for: word).map { Suggestion(key: word, title: "", url: $0, kind: .suggested) }
        }
    }
}
