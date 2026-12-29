import Foundation

extension Browser {
    /// The tab in this window's row showing that kind of page, if any.
    func pageTab(_ kind: InternalPage.Kind) -> Tab? {
        tabs.first { $0.page?.kind == kind }
    }

    /// ⌘, ⌘Y ⇧⌘J and the menus: the page's tab, brought forward if it is
    /// open, made otherwise. An empty tab in front becomes the page rather
    /// than being left behind it; a private one doesn't — these pages are
    /// never private, as Chrome's settings never open in an incognito
    /// window — and the page opens beside it. A grouped page reopened with
    /// ⇧⌘T returns to its old place instead of taking an empty tab's.
    @discardableResult
    func show(_ page: InternalPage, restoring ghost: Ghost? = nil) -> Tab {
        // A pop-up window holds its one page: Search's own open beside it.
        // Nor does the private window: Search's pages are in a regular one.
        if privateWindow { return windows.regularWindow(profile: profileID, foreground: true).show(page) }
        if websitePopup { return tabDestination.show(page) }
        if page.kind == .settings, let detail = page.detail, let section = SettingsPanel.Page.named( detail) {
            settingsPage = section
        }
        // Reopening the selected page does not cause another appearance.
        if page.kind == .passwords, active?.page?.kind == .passwords { passwordList.changed() }
        if page.kind == .history, pageTab(.history) == nil { recallMode = .history }
        let tab: Tab
        if let open = pageTab(page.kind) {
            tab = open
            // Asked for another section, or another browser to bring
            // things from: the open tab moves there, without a step back.
            if page.detail != nil, open.page != page {
                if page.kind == .settings { tabSettings.queries.removeValue(forKey: open.id) }
                open.show(page, stepping: false)
                objectWillChange.send()
            }
        } else {
            if ghost == nil, let blank = active, blank.isBlank, !blank.shy, !blank.bench, blank.pin == nil,
               blank.draft.isEmpty, typed.isEmpty {
                tab = blank
            } else {
                tab = Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
                prepare(tab)
                if let ghost {
                    let group = regroup(ghost)
                    tab.groupID = group.id
                    tab.name = ghost.name
                    tabs.insert(tab, at: safeInsertionIndex(ghost.index))
                    if group.back { arrangeGroupedTabs() }
                } else {
                    tabs.insert(tab, at: placeForNew())
                }
            }
            tab.show(page)
        }
        if launching { dismiss() }
        summoning = false
        editing = false
        typed = ""
        if activeID != tab.id { select(tab) }
        writeSessionSoon()
        return tab
    }

    /// From one of these pages to another — Settings' "Passwords…", Bring
    /// Things Over's "Show bookmarks": the same tab goes there, and Back
    /// comes back, as a link would. Unless that page is already open in a
    /// tab of its own, which is then the one shown.
    func lead(to page: InternalPage) {
        guard let here = active, here.page != nil, pageTab(page.kind) == nil else {
            show(page)
            return
        }
        if page.kind == .settings, let detail = page.detail, let section = SettingsPanel.Page.named( detail) {
            settingsPage = section
        }
        here.show(page)
        writeSessionSoon()
    }

    /// The page's tab closed, as ⌘W would close it. For the bench, and the
    /// last few callers that put a panel away.
    func putAway(_ kind: InternalPage.Kind) {
        guard let tab = pageTab(kind) else { return }
        close(tab)
    }

    /// Settings moved to another of its sections: the tab's address says
    /// so, and comes back there after a relaunch.
    func settingsMoved(to section: SettingsPanel.Page) {
        guard let tab = pageTab(.settings), tab.page?.detail != section.rawValue else { return }
        tab.show(InternalPage(.settings, section.rawValue), stepping: false)
        writeSessionSoon()
    }
}
