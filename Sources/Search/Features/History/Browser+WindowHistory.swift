import WebKit

extension Browser {
    /// The space on screen's: its profile's (see Profiles.swift), or its own
    /// when it is signed out of the others (see ProfileDirectory.history).
    var history: History { profileStores.history(spaceID) }

    /// Where a tab's visits go: the history of the space whose store it
    /// uses, wherever the tab is now, a parked space's or a pin's included.
    func history(of tab: Tab) -> History {
        profileStores.history(of: tab.store)
    }

    // MARK: - what is kept, and getting rid of it

    enum RecallMode {
        case history, clearing
    }

    /// History, in a tab.
    var recalling: Bool {
        get { pageTab(.history) != nil }
        set {
            if newValue {
                // With the spaces out and Settings › Spaces' switch on,
                // beside the tray instead (SpacesSpread.swift).
                if !takenBySpread(.history) { show(InternalPage(.history)) }
            } else {
                leaveSpread(.history)
                putAway(.history)
            }
        }
    }
    /// Downloads, in a tab.
    var hoarding: Bool {
        get { pageTab(.downloads) != nil }
        set {
            if newValue {
                if !takenBySpread(.downloads) { show(InternalPage(.downloads)) }
            } else {
                leaveSpread(.downloads)
                putAway(.downloads)
            }
        }
    }

    /// Downloads, wherever Settings › Downloads › Open Downloads says.
    /// `toggles`: the button, which closes the list or the panel it opened,
    /// as a second press on an extension's button does; ⇧⌘J and the menu
    /// only ever show, as they do the tab.
    func showDownloads(toggles: Bool = false) {
        // With the spaces out, beside the tray, whatever the setting says.
        if takenBySpread(.downloads) { return }
        switch prefs.downloadsOpening {
        case .tab:
            hoarding = true
        case .popover:
            downloadsHanging = toggles ? !downloadsHanging : true
        case .panel:
            toggleDownloadsPanel(closes: toggles)
        }
    }

    /// History › Clear Browsing Data…, from the menu, its shortcut, or
    /// ⇧⌘Delete with a page editor focused. The clearing controls are part
    /// of History, so the page comes out first; History opening afresh puts
    /// the mode back to its list (see show), so the mode is set after it is
    /// out, not before (#749).
    func clearBrowsingData() {
        // Open the clearing controls in the same browser that hosts History for a private window or site pop-up (see show(_:)).
        if privateWindow {
            windows.regularWindow(profile: profileID, foreground: true).clearBrowsingData()
            return
        }
        if websitePopup {
            tabDestination.clearBrowsingData()
            return
        }
        recalling = true
        recallMode = .clearing
    }

    /// Cookies, caches, local storage — everything a site left on this Mac,
    /// in every space. Clearing it signs you out of everything, which is
    /// the point.
    func clearSites(then done: @escaping () -> Void = {}) {
        pageServices.panels.forgetKept()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let sessions = pageServices.sessions.cookies
        let cleared = DispatchGroup()
        // This profile's: another profile is another browser.
        for store in directory.stores(of: profileID) {
            sessions.forget(store)
            cleared.enter()
            store.removeData(ofTypes: types, modifiedSince: .distantPast) {
                sessions.forgotten(store)
                cleared.leave()
            }
        }
        cleared.notify(queue: .main, execute: done)
        // And the tabs Backups kept copies of (see Backups).
        windows.journals.backups.wipe()
        announce("Signed out of everything")
    }

    /// Only what was fetched to draw pages, not what identifies you: the
    /// HTTP caches, and the copies sites' service workers keep in Cache
    /// Storage. Without those a worker answering from its own copy kept
    /// serving a site's old version through every clear (idea 793). The
    /// workers themselves stay, with the push subscriptions and offline data
    /// they hold: one that finds its copy gone fetches the page again, and
    /// Cookies and sign-ins removes them as it removes everything.
    func clearCache(then done: @escaping () -> Void = {}) {
        let types: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
            WKWebsiteDataTypeFetchCache,
        ]
        let sessions = pageServices.sessions.cookies
        let cleared = DispatchGroup()
        for store in directory.stores(of: profileID) {
            cleared.enter()
            store.removeData(ofTypes: types, modifiedSince: .distantPast) { cleared.leave() }
        }
        // And what Search fetched itself through its proxied session
        // (ProxySessions.session: extensions from the Web Store, update
        // checks), kept in ~/Library/Caches beside WebKit's (idea 1438).
        URLCache.shared.removeAllCachedResponses()
        cleared.notify(queue: .main, execute: done)
        announce("Cache cleared")
    }

    /// `space`: nil for everywhere you have been, or a space for the
    /// history it keeps alone, chosen in History's Clear… (see historyScopes).
    /// `span`: how far back to clear (#1835), with a start date for Custom….
    func clearHistory(in space: UUID? = nil, span: History.Span = .all, since custom: Date? = nil,
                      now: Date = Date(), calendar: Calendar = .current) {
        let cutoff = span.cutoff(now: now, calendar: calendar, custom: custom)
        if span == .custom {
            guard let cutoff, cutoff <= now else { return }
        }
        pageServices.panels.forgetKept()
        let all = profileStores.spaces().map(\.id)
        let forgotten: [UUID]
        if let space {
            profileStores.history(space).forget(since: cutoff)
            // The spaces that write to that history: it alone, or the ones signed in together.
            forgotten = directory.ownsStore(space) ? [space] : all.filter { !directory.ownsStore($0) }
        } else {
            forgotten = all
            // Everywhere you have been: the signed-out spaces' own histories too.
            for history in directory.histories(of: profileID) { history.forget(since: cutoff) }
            // The tabs Search closed by itself are pages you have been to.
            archive.clear(since: cutoff)
            // And so are the tabs and windows you closed (#749): this
            // profile's windows, another profile being another browser.
            for browser in windows.all where browser.profileID == profileID {
                browser.forgetClosed(since: cutoff)
            }
            windows.forgetClosed(spaces: Set(all), since: cutoff)
            windows.journals.closed.forgetClosed(spaces: Set(all), since: cutoff)
        }
        if let cutoff {
            // A partial clear: where files came from in the range, and the
            // copies Backups kept of the rows of tabs from that day on.
            fetches.forgetAddresses(of: profileID, since: cutoff)
            windows.journals.backups.wipe(since: cutoff, calendar: calendar)
        } else {
            // Where links went is a list of where you have been, too.
            let choices = LinkChooser.cleared(prefs.linkChoices, spaces: Set(forgotten))
            if choices != prefs.linkChoices { prefs.linkChoices = choices }
            // The sites' icons are a list of where you have been, too, and so
            // are the searches learned from sites visited (SiteSearch.swift).
            // Every space shares them, so they go whichever history does.
            pageServices.display.icons.forgetAll()
            pageServices.learnedSites.forget()
            fetches.forgetAddresses(of: profileID)
            // The copies Backups keeps of every row of tabs are where you have
            // been too: all of them go, whichever history was cleared.
            windows.journals.backups.wipe()
        }
        switch span {
        case .lastHour: announce("Cleared the last hour")
        case .today: announce("Cleared today's history")
        case .todayAndYesterday: announce("Cleared today and yesterday")
        case .lastDay: announce("Cleared the last 24 hours")
        case .lastWeek: announce("Cleared the last 7 days")
        case .lastMonth: announce("Cleared the last 30 days")
        case .all, .custom: announce("History cleared")
        }
    }

    /// The histories this window's spaces keep, for Clear…'s choice: the one
    /// the first space shares with the spaces signed in with it, named for
    /// them all, then each signed-out space's own. None while there is only
    /// the one history, so nothing is shown to choose from.
    var historyScopes: [(space: UUID, name: String)] {
        guard prefs.usesSpaces else { return [] }
        let apart = spaces.filter { directory.ownsStore($0.id) }
        guard !apart.isEmpty else { return [] }
        let shared = spaces.filter { !directory.ownsStore($0.id) }
        let first = shared.first.map { [(space: $0.id, name: shared.map(\.name).joined(separator: ", "))] } ?? []
        return first + apart.map { (space: $0.id, name: $0.name) }
    }

    /// The last few places, for the History menu.
    var recentlyVisited: [History.Trace] {
        history.recent()
    }
}
