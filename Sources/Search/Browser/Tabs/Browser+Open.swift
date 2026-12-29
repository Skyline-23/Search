import AppKit
import WebKit

extension Browser {
    /// A link opened from a page lands next to the page it came from, not at
    /// the far end of the row — unless it is one of a batch, which keeps the
    /// order it came in.
    ///
    /// `link`: opened out of a page by a click (⌘-click, the middle button):
    /// after the ones that page already opened (see placeForLink).
    ///
    /// `from`: the tab it was opened out of. A private one's opens private,
    /// in the same store, as a link that asks for a new window already does.
    ///
    /// `mayWait`: opened behind the page by hand, or one of a batch of links
    /// from another app. With Settings › Tabs › Load background tabs when
    /// you go to them, such a tab keeps its address and loads nothing until
    /// it is gone to, as a tab brought back from the last session does. A
    /// tab in front always loads, and so does one an extension opens, which
    /// may be waiting on its page.
    /// `keepingHistory`: a duplicate's in-memory state, only within the
    /// same browsing store and privacy mode as the source.
    @discardableResult
    func open(_ url: URL, foreground: Bool, atEnd: Bool = false, from source: Tab? = nil, mayWait: Bool = false,
              link: Bool = false, loose: Bool = false, keepingHistory: Keepsake? = nil) -> Tab {
        if websitePopup {
            return tabDestination.open(url, foreground: foreground, atEnd: atEnd, from: source ?? active, mayWait: mayWait, link: link,
                                       loose: loose, keepingHistory: keepingHistory)
        }
        // One of Search's own pages, from a link, a script or another app:
        // its own tab, one of each (see InternalPages.swift).
        if let own = InternalPage(url: url) { return show(own) }
        // An extension's own page is served only to a view built from that
        // extension's configuration.
        let url = Browser.page(url)
        // The private window holds private tabs alone: an extension's page,
        // which is never one, opens in a regular window of the profile.
        if privateWindow, Browser.extensionHost(of: url) != nil {
            return windows.regularWindow(profile: profileID, foreground: foreground).open(url, foreground: foreground, atEnd: atEnd)
        }
        let page = Browser.extensionConfiguration(for: url, profileID: profileID)
        // A new tab is in this window's space, with its sign-ins — not the
        // space of whichever window is in front, when this one is behind it.
        let tab = if let source, source.shy, page == nil {
            Tab(services: pageServices, shy: true, configuration: pageServices.configuration(shy: true, space: spaceID, store: source.store))
        } else if privateWindow {
            Tab(services: pageServices, shy: true, configuration: pageServices.configuration(shy: true, space: spaceID))
        } else {
            Tab(services: pageServices, configuration: page ?? pageServices.configuration(space: spaceID))
        }
        prepare(tab)
        tab.forLink = link
        // A link opened from a grouped tab joins its group, only while groups
        // are on: turned off, they sleep, and nothing new goes into one.
        // `loose`: the floating new tab or ⌘K's, which is ⌘T's tab and came
        // from no page. Raised over a grouped tab it went into that group,
        // where a blank ⌘T's tab never did; it goes where that one goes.
        let joins = prefs.usesTabGroups && !loose && !tab.shy && !tab.bench
        if joins, let source { tab.groupID = source.groupID }
        // Raised by New Tab in Group: the end of that group (newTab(inGroup:)).
        let into = loose && launching && prefs.usesTabGroups && !tab.shy && !tab.bench
            ? launchGroup.flatMap { id in tabGroups.firstIndex { $0.id == id } } : nil
        if let into {
            tab.groupID = tabGroups[into].id
            tabGroups[into].collapsed = false
        }
        let apart = loose && prefs.usesTabGroups && source.map { group(of: $0) != nil } == true
        tabs.insert(tab, at: into.map { endOfGroup(tabGroups[$0].id, in: tabs) }
                    ?? (atEnd ? tabs.count : link ? placeForLink(from: source) : apart ? placeForNewTab() : placeForNew()))
        if link, !atEnd, !foreground || frontLinksBeside { noteLink(tab, from: source) }
        if !foreground { openedBehindLast = tab.id }
        if let keepingHistory, page == nil, let source, source.address == url,
           tab.shy == source.shy, tab.store === source.store {
            tab.restore(url: url, title: source.title, state: keepingHistory.state)
            tab.wake()
        } else if mayWait, !foreground, prefs.lazyTabs, page == nil {
            tab.restore(url: url, title: "")
        } else {
            tab.go(to: url)
        }
        if foreground {
            leaving()
            activeID = tab.id
            editing = false
            typed = ""
        }
        return tab
    }

    /// An extension's page sending its own tab to a website — 1Password's
    /// "Sign in" does, when its Mac app isn't connected. The page's view was
    /// built from the extension's configuration, which WebKit keeps to that
    /// extension's own pages, so the load went nowhere and the button did
    /// nothing. The tab is swapped where it stands for an ordinary one on
    /// the site: to the eye, the page went there. The other way round too:
    /// an extension sending a website's tab to one of its own pages.
    func replace(_ tab: Tab, going url: URL) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let page = Browser.extensionConfiguration(for: url, profileID: profileID)
        // A private window holds no extension's page: it opens in the
        // profile's regular window instead, and the private tab stays as it
        // is, on its page, in its own store.
        if page != nil, Browser.extensionPageGoesToRegularWindow(privateWindow: privateWindow) {
            windows.regularWindow(profile: profileID, foreground: true).open(url, foreground: true)
            return
        }
        let fresh = Tab(services: pageServices, shy: tab.shy, bench: tab.bench, configuration: page ?? websiteConfiguration(for: tab))
        // Preserve the sign-in popup's link to the page that opened it —
        // and, since a website can now start the swap, what you made of the
        // tab: a pinned one stays pinned, a named one keeps its name.
        fresh.opener = tab.opener
        fresh.popup = tab.popup
        fresh.pin = tab.pin
        fresh.listed = tab.listed
        // And it stays the same pin. With no id of its own it would be given
        // a new one, and every other window would close its tab for the old
        // pin and make a sleeping one for the new, losing the page it had
        // there; with no home, the page it was pinned at would become
        // wherever this swap went; and a pin every space shows would be
        // written back as this space's own (see writeSession).
        fresh.pinID = tab.pinID
        fresh.home = tab.home
        fresh.everywhere = tab.everywhere
        fresh.name = tab.name
        fresh.pinTitle = tab.pinTitle
        prepare(fresh)
        fresh.groupID = tab.groupID
        let wasActive = activeID == tab.id
        replaceSplitMember(tab.id, with: fresh.id)
        tabs[index] = fresh
        fresh.go(to: url)
        if wasActive { activeID = fresh.id }
        tab.close()
        rememberSession()
    }

    /// Whether an extension's page swapped into a tab goes to a regular
    /// window instead (see replace(_:going:)): only from a private window.
    static func extensionPageGoesToRegularWindow(privateWindow: Bool) -> Bool { privateWindow }

    /// The normal configuration for `tab` to show a website in this window.
    /// A private tab stays private, and keeps its own sign-ins when it
    /// had them; an extension's page it showed was in that extension's
    /// store, so going back to the web takes a new private one.
    func websiteConfiguration(for tab: Tab) -> WKWebViewConfiguration {
        tab.shy ? pageServices.configuration(shy: true, space: spaceID, store: tab.store.isPersistent ? nil : tab.store)
            : pageServices.configuration(space: spaceID)
    }

    /// An address from before extensions moved to chrome-extension://, as
    /// it is now; any other, as it is.
    static func page(_ url: URL) -> URL {
        if #available(macOS 15.4, *) { return Extensions.current(url) }
        return url
    }

    /// The extension an address belongs to, or nil for the web.
    static func extensionHost(of url: URL) -> String? {
        guard #available(macOS 15.4, *) else { return nil }
        let url = Extensions.current(url)
        return url.scheme == Extensions.scheme ? url.host : nil
    }

    /// The configuration for an extension's page, or nil for anything else.
    static func extensionConfiguration(for url: URL, profileID: UUID) -> WKWebViewConfiguration? {
        guard #available(macOS 15.4, *) else { return nil }
        let url = Extensions.current(url)
        guard url.scheme == Extensions.scheme else { return nil }
        guard let context = Extensions.of(profileID).controller.extensionContext(for: url),
              let configuration = context.webViewConfiguration else { return nil }
        ExtensionSandbox.attach(configuration, for: context)
        return configuration
    }

    /// A page for the bench: at the end of the row, behind whatever you are
    /// looking at, and marked as not yours. `shy`: a private one, for a test run.
    /// `agent`: a coding agent's (AgentControl), marked as such.
    @discardableResult
    func benchOpen(_ url: URL, shy: Bool = false, agent: Bool = false) -> Tab {
        // Every tab of the private window is private, a script's too.
        let shy = shy || privateWindow
        let url = Browser.page(url)
        // Its own window's store, as every tab made for a window: left to
        // Tab, it would be the space last in front's, and the bench opens
        // into a window without bringing it forward (another profile's).
        let tab = Tab(services: pageServices, shy: shy, bench: true,
                      configuration: shy ? pageServices.configuration(shy: true, space: spaceID) : Browser.extensionConfiguration(for: url, profileID: profileID) ?? pageServices.configuration(space: spaceID))
        tab.agent = agent
        prepare(tab)
        tabs.append(tab)
        tab.go(to: url)
        return tab
    }

    /// A link from another app. A blank tab with nothing typed in it takes
    /// the page rather than staying behind as an empty one; otherwise the
    /// page gets a tab of its own, in front.
    func arrive(_ url: URL) {
        if let active, active.isBlank, typed.isEmpty, !active.floating {
            active.forLink = true
            active.go(to: url)
            editing = false
        } else {
            open(url, foreground: true).forLink = true
        }
    }

    /// A bookmark, or a page from a list of them: into the tab you are on,
    /// the way every bookmarks bar has ever worked — into a new one with ⌘
    /// held, or when the one you are on is busy playing in the float.
    func visit(_ url: URL) {
        let apart = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
        if let active, !apart, !active.floating {
            active.go(to: url)
            editing = false
            typed = ""
        } else {
            open(url, foreground: true, from: active)
        }
    }

    /// A bookmark, from the bar, the Bookmarks menu or a list of them: in a
    /// tab of its own, never in place of the one you are on (Drice: opened
    /// from a pin, it took the pin's place). An empty new tab is the one
    /// exception, since nothing is lost by using it. With ⌘ it opens behind.
    /// A new tab's site tile whose page is pinned in this space: that pin,
    /// rather than the page a second time in a tab of its own (#1854). Its
    /// home address, or the page it is on now. ⌘-click still opens a tab.
    func openTile(_ url: URL, behind: Bool? = nil) {
        let behind = behind ?? NSApp.currentEvent?.modifierFlags.contains(.command) ?? false

        if !behind, let pin = pinned(at: url) {
            editing = false
            typed = ""
            select(entry(pin), taking: true)
        } else if launching {
            open(url, foreground: !behind, from: active, mayWait: behind, loose: true)
        } else {
            openBookmark(url)
        }
    }

    /// A bookmark in the sidebar. With Bookmarks go to their open tab on,
    /// a plain click selects the tab of this space already on it, the one in
    /// front first. Nothing ties that tab to the bookmark. ⌘ opens another.
    func openSideBookmark(_ url: URL, behind: Bool? = nil) {
        let behind = behind ?? NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
        if prefs.sideBookmarksReuse, !behind, let tab = openTab(for: url) {
            editing = false
            typed = ""
            tab.goToSection(of: url)
            select(entry(tab), taking: true)
        } else {
            openBookmark(url)
        }
    }

    /// The pin of this space kept for `url`, or on it.
    func pinned(at url: URL) -> Tab? {
        let pins = tabs.filter { $0.pin != nil && !$0.shy && !$0.bench && !hides($0) }
        return pins.first { $0.home.map { Browser.samePage(url, $0) } ?? false }
            ?? pins.first { Browser.samePage(url, $0.address) }
    }

    func openBookmark(_ url: URL) {
        let behind = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
        if !behind, let active, active.isBlank || active.page?.kind == .bookmarks, active.pin == nil, !active.floating {
            active.go(to: url)
            editing = false
            typed = ""
        } else {
            open(url, foreground: !behind, from: active, mayWait: behind)
        }
    }

    /// A folder's bookmarks, not those of the folders in it, each in a new
    /// tab behind this one, at the end: Open All in New Tabs, and a
    /// middle-click on a folder of the bookmarks bar (idea 959).
    func openAll(_ folder: Bookmark) {
        for url in (folder.children ?? []).compactMap({ $0.url.flatMap(URL.init(string:)) }) {
            open(url, foreground: false, atEnd: true, from: active, mayWait: true)
        }
    }

    /// A bookmark picked from the button's list or the full one. Either
    /// goes as the page starts: the list off the button used to stay open
    /// over the page it had just sent you to. A middle-click opens it in a
    /// new tab behind this one and leaves the list open for the next; with
    /// ⇧ it goes to the new tab, and the list closes.
    func pickBookmark(_ url: URL, inNewTab: Bool = false) {
        let foreground = !inNewTab || NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        if foreground {
            // From the Bookmarks tab, the bookmark opens in it, as Chrome's
            // manager does; Back comes back to the list.
            bookmarksOpen = false
        }
        if inNewTab {
            open(url, foreground: foreground, from: active, mayWait: true)
        } else {
            openBookmark(url)
        }
    }

    /// Pages in a window of their own, in this window's space, the first in
    /// front. The empty tab a new window starts with goes once they are in,
    /// as it does for a window an extension opens. Used, for one, by the
    /// bookmarks bar's Open in New Window and Open All in New Window.
    func openInNewWindow(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let fresh = windows.makeWindow(record: WindowRecord(space: spaceID))
        for (index, url) in urls.enumerated() {
            fresh.open(url, foreground: index == 0, atEnd: true, mayWait: true)
        }
        for blank in fresh.tabs where blank.isBlank && !blank.bench { fresh.close(blank) }
        windows.open(fresh, frame: nil)
    }

    /// A page in a new tab, paired with the one on screen as a tab's Open in
    /// Split View pairs it. Used, for one, by the bookmarks bar's Open in
    /// Split View.
    func openInSplit(_ url: URL) {
        guard prefs.splitView else { return }
        openInSplit(open(url, foreground: false, from: active))
    }

    /// A link ⌥-clicked: in a tab of its own beside the page it came from,
    /// the two as a pair, with the keys, as the link's Open Link in Split
    /// View makes it. A pair that can't be made leaves it behind, as there.
    func openLinkBeside(_ url: URL, from opener: Tab) {
        guard tabs.contains(where: { $0.id == opener.id }) else { return }
        let tab = open(url, foreground: false, from: opener, link: true)
        pair(tab, with: opener, onLeft: false)
    }

    /// A page in a tab that keeps nothing, as ⌘⇧N makes one, already on its
    /// way there. Not `open(_:foreground:)`, whose tab is private only when
    /// the one it comes from is. Used, for one, by the bookmarks bar's Open
    /// in Private Tab.
    func openShy(_ url: URL) {
        withPrivateTabDestination { $0.addPrivateTab(at: url) }
    }

    private func addPrivateTab(at url: URL) {
        let tab = Tab(services: pageServices, shy: true, configuration: pageServices.configuration(shy: true, space: spaceID))
        adopt(tab)
        tab.go(to: url)
        leaving()
        activeID = tab.id
        typed = ""
        editing = false
    }

    /// Pages in a tab group of their own, under `name`. A group made from a
    /// tab's menu opens with its name ready to be typed; this one is named
    /// already, so it doesn't. Used, for one, by the bookmarks bar's Open All
    /// in Tab Group.
    @discardableResult
    func openInTabGroup(_ urls: [URL], named name: String) -> UUID? {
        guard prefs.usesTabGroups, !urls.isEmpty else { return nil }
        let opened = urls.enumerated().map { index, url in
            open(url, foreground: index == 0, atEnd: true, mayWait: true)
        }
        let id = addTabGroup(containing: opened[0])
        renameTabGroup(id, to: name)
        editingGroupID = nil
        for tab in opened.dropFirst() { move(tab, toGroup: id) }
        return id
    }

    /// A new tab from a double-click on the row or the command list, where
    /// ⌘T's floating field never comes up: private with New tabs are
    /// private (see launch()).
    @discardableResult
    func newTabByHand() -> Tab {
        prefs.newTabsArePrivate ? newShyTab() : newTab()
    }

    /// ⌘N's window with New tabs are private: a private tab in front, and
    /// the empty regular tab it opened with gone.
    func beginPrivate() {
        dropIdleBlanks(besidesPrivate: addBlankPrivateTab().id)
    }

    /// ⌘⇧N. A tab that keeps nothing — its own cookies, its own sign-ins, no
    /// history, and no place in tomorrow's session.
    @discardableResult
    func newShyTab() -> Tab {
        withPrivateTabDestination { $0.addBlankPrivateTab() }
    }

    /// Where a private tab asked for here goes: the profile's private
    /// window, with Settings › Tabs › Open private tabs in a separate window;
    /// otherwise this window's row, as it always did.
    private func withPrivateTabDestination<Result>(_ add: (Browser) -> Result) -> Result {
        if !privateWindow && prefs.privateTabsInSeparateWindow {
            return windows.privateWindow(profile: profileID, add)
        }
        return add(websitePopup ? tabDestination : self)
    }

    @discardableResult
    func addBlankPrivateTab() -> Tab {
        // With every window closed, ⇧⌘N brings the closed window back, and a
        // window that held nothing but an empty tab came back with it beside
        // the private one: two tabs, the regular one first (idea 1415). Only
        // then, and only a tab nothing was typed into.
        let cameBack = shut && !isPopup && !tucked
        defer { if cameBack { dropIdleBlanks(besidesPrivate: activeID) } }
        comeBackIfShut()
        // Never two empty private tabs, as ⌘T never makes two empty ones:
        // one already open is moved to the chosen position.
        // Not one with words typed in it, nor any with ⌘T always opens
        // another tab on (see newTab()).
        if !prefs.newTabEveryTime,
           let blank = tabs.last(where: { $0.isBlank && $0.shy && !$0.bench && split(for: $0) == nil && !holdsWords($0) }) {
            placeBlank(blank)
            if activeID != blank.id {
                keepDraft()
                leaving()
            }
            activeID = blank.id
            summoning = false
            typed = ""
            blank.draft = ""
            editing = false
            focusRequest += 1
            return blank
        }
        keepDraft()
        let tab = Tab(services: pageServices, shy: true, configuration: pageServices.configuration(shy: true, space: spaceID))
        prepare(tab)
        tabs.insert(tab, at: placeForNewTab())
        leaving()
        activeID = tab.id
        summoning = false
        typed = ""
        editing = false
        focusRequest += 1
        announce("A tab that keeps nothing")
        return tab
    }

    /// The empty regular tabs of a window that came back for a private tab
    /// and holds nothing else of the regular kind: a window opening on its
    /// private tab alone, as Safari and Chrome open theirs. A pin, a page, a
    /// grouped tab or one with words typed in it keeps them all.
    private func dropIdleBlanks(besidesPrivate id: Tab.ID?) {
        guard let id, tabs.contains(where: { $0.id == id && $0.shy }) else { return }
        let regular = tabs.filter { !$0.shy && !$0.bench }
        let idle = regular.filter(isIdleBlank)
        guard !idle.isEmpty, idle.count == regular.filter({ $0.pin == nil }).count else { return }
        for tab in idle { close(tab) }
    }

    /// An empty tab nothing was done with: no pin, no words typed, not in a
    /// split or a group. Closing it loses nothing.
    func isIdleBlank(_ tab: Tab) -> Bool {
        tab.pin == nil && tab.isBlank && tab.draft.isEmpty && split(for: tab) == nil && group(of: tab) == nil
    }

    /// ⌘D or Duplicate in a tab's menu. The same page and its Back and Forward.
    func duplicate(_ original: Tab? = nil) {
        guard let source = original ?? active, let url = source.address else { return }
        let store = source.store
        let hasHistory = source.built.map { $0.url == url && ($0.canGoBack || $0.canGoForward) } ?? true
        // Selecting a sleeping tab can wake it or catch it up to another
        // window. Read its history first and keep it only for the same page.
        let history = hasHistory && !url.isFileURL ? source.keepsake.map(Keepsake.init) : nil
        if original != nil { select(source) }
        guard let current = source.address else { return }
        open(current, foreground: true, from: source,
             keepingHistory: current == url && source.store === store ? history : nil)
    }

    /// ⌘⇧V, when nothing is being typed. What is in the clipboard, if it is a
    /// place — or a search — in the tab you're on.
    func pasteAndGo() {
        if toLittle("tabs.pasteAndGo") { return }
        guard let text = NSPasteboard.general.string(forType: .string),
              let url = destination(for: text.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            refusals += 1
            return
        }
        (active ?? tabs.first)?.go(to: url)
        editing = false
        typed = ""
    }
}
