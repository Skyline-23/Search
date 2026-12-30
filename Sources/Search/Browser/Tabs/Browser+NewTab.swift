import Foundation
import Combine

extension Browser {
    @discardableResult
    func newTab() -> Tab {
        if websitePopup {
            return active?.shy == true ? tabDestination.newShyTab() : tabDestination.newTab()
        }
        // On a private tab, a new one is private too: ⌘T from a page that
        // keeps nothing and landing on one that keeps everything is how a
        // private search ends up in the history.
        if privateWindow || active?.shy == true {
            return newShyTab()
        }
        // An extension's new tab page, if one asked and you said yes. One
        // added since that also asks is still asked, over the page it would
        // take the place of: which one has new tabs stays yours to say.
        if #available(macOS 15.4, *), let page = extensionOwner.newTabPage {
            let tab = open(page, foreground: true)
            summoning = false
            // The keys go to the address field, empty, over the extension's
            // page, as Chrome and Safari give a new tab's to theirs (#1627),
            // unless that page focused a box of its own last time.
            typed = ""
            if coverExtensionNewTab(tab) {
                editing = true
                focusRequest += 1
            } else {
                editing = false
            }
            rememberSession()
            extensionOwner.offerNewTabPage(into: tab)
            return tab
        }
        // Reuse an empty tab at the chosen position: repeated ⌘T must not
        // leave a row of identical empty tabs. Never one in a group: ⌘T's
        // tab is in none, and an empty tab left in a group took the page
        // typed next into it (#1151). Never one with words typed in it
        // either: ⌘T there cleared them, and opened nothing (#1945); they
        // stay in it, and the new tab is another. With Settings › Tabs ›
        // ⌘T always opens another tab, none is reused, as in Safari.
        if !prefs.newTabEveryTime,
           let blank = tabs.last(where: { $0.isBlank && !$0.bench && !$0.shy && split(for: $0) == nil
                                          && !(prefs.usesTabGroups && group(of: $0) != nil) && !holdsWords($0) }) {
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
            rememberSession()
            // Asked here too: the blank a window opens with is the one the
            // first ⌘T after adding an extension lands on.
            if #available(macOS 15.4, *) { extensionOwner.offerNewTabPage(into: blank) }
            return blank
        }
        keepDraft()
        let tab = Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
        prepare(tab)
        tabs.insert(tab, at: placeForNewTab())
        leaving()
        activeID = tab.id
        summoning = false
        typed = ""
        editing = false
        focusRequest += 1
        rememberSession()
        if #available(macOS 15.4, *) { extensionOwner.offerNewTabPage(into: tab) }
        return tab
    }

    /// The blank in front keeps what was typed in it, for when it is gone
    /// back to, as select() keeps it.
    func keepDraft() {
        if !summoning, let here = active, here.isBlank { here.draft = typed }
    }

    /// A new tab with words typed in it: the field's, for the one in front
    /// (not ⌘K's, which were for finding a tab), its draft for the others.
    func holdsWords(_ tab: Tab) -> Bool {
        guard tab.id == activeID else { return !tab.draft.isEmpty }
        return !summoning && !typed.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Escape, with Settings › Keyboard & Mouse › Escape stops a page that is
    /// loading on, once nothing else wanted it: the page in front stops, as
    /// the ✕ in place of reload does (#1950; idea 1636). A page done loading
    /// keeps Escape for itself.
    /// Where Escape on a new tab never sent anywhere goes back to: the tab
    /// touched last, of those still open. Not a pin holding no page: put
    /// down with ⌘W, or not opened since launch, it is closed as far as you
    /// can tell, and Escape woke it (#2141). Nil keeps the new tab.
    static func escapeBack(from blank: Tab, among tabs: [Tab]) -> Tab? {
        tabs.filter { $0.id != blank.id && !($0.pin != nil && $0.asleep) }
            .max { $0.touched < $1.touched }
    }

    func escapeStops() -> Bool {
        guard prefs.escapeStopsLoading, let tab = active, tab.isWeb, tab.loading else { return false }
        tab.stop()
        return true
    }

    /// The extension's new tab page ⌘T just opened, until it has loaded,
    /// and whose page it is. `trusted`: opened with no field over it, as the
    /// page focused a box of its own the last time (see coverExtensionNewTab).
    final class OwnBoxWatch {
        let tab: Tab.ID
        let extensionID: String
        let trusted: Bool
        var check: AnyCancellable?

        init(tab: Tab.ID, extensionID: String, trusted: Bool) {
            self.tab = tab
            self.extensionID = extensionID
            self.trusted = trusted
        }
    }

    /// The extension's new tab page focused a box of its own as it loaded
    /// the last time it was opened, so the next ⌘T leaves the field down
    /// and the page takes the keys at once, rather than the field coming up
    /// and going away again a moment later.
    static func ownBoxKey(_ extensionID: String) -> String { "extensions.newtab.ownbox.\(extensionID)" }

    /// Sets the watch on the extension's new tab page ⌘T just opened, and
    /// says whether the field should come up over it: true unless that
    /// extension's page focused a box of its own last time.
    private func coverExtensionNewTab(_ tab: Tab) -> Bool {
        guard #available(macOS 15.4, *), let id = extensionOwner.newTabPageID else {
            ownBoxWatch = nil
            return true
        }
        let trusted = extensionOwner.defaults.bool(forKey: Browser.ownBoxKey(id))
        ownBoxWatch = OwnBoxWatch(tab: tab.id, extensionID: id, trusted: trusted)
        return !trusted
    }

    /// An extension's new tab page with a search box of its own, focused as
    /// it loads (`autofocus`, or `focus()` from its script): the field over
    /// it is put away, so what you type goes into the page's box, as before
    /// 1.0.22. A page that focuses nothing keeps the field (#1627). Only
    /// while the field is still up, empty, over that same tab: a key already
    /// typed into the field, or another tab, and nothing changes. Asked as
    /// it finishes loading and twice more within a second, for a page whose
    /// script focuses its box a moment later.
    ///
    /// What it finds is kept for that extension: the next ⌘T opens its page
    /// with no field at all (`trusted`). If that page then focuses nothing,
    /// the field comes up after all, and is kept up the time after.
    func watchOwnBox(_ tab: Tab, tries: Int = 3) {
        guard let watch = ownBoxWatch, watch.tab == tab.id else { return }
        guard #available(macOS 15.4, *), stillWatching(watch), let web = tab.built
        else { ownBoxWatch = nil; return }
        // A second shortcut replaces the watch. It must also cancel a
        // delayed retry from the first page, even if its tab stays open.
        watch.check = web.evaluation(Browser.ownBox).sink { [weak self, weak tab, weak watch, weak web] value in
            guard let self, let watch, self.ownBoxWatch === watch else { return }
            guard let tab, let web, tab.built === web, self.stillWatching(watch)
            else { self.ownBoxWatch = nil; return }
            if value as? Bool == true {
                self.ownBoxWatch = nil
                self.extensionOwner.defaults.set(true, forKey: Browser.ownBoxKey(watch.extensionID))
                if !watch.trusted { self.editing = false }
            } else if tries > 1 {
                watch.check = Just(()).delay(for: .milliseconds(400), scheduler: DispatchQueue.main)
                    .sink { [weak self, weak tab, weak watch] in
                        guard let self, let tab, let watch, self.ownBoxWatch === watch else { return }
                        self.watchOwnBox(tab, tries: tries - 1)
                    }
            } else {
                self.ownBoxWatch = nil
                guard watch.trusted else { return }
                // Kept down for a box the page no longer focuses: the
                // field comes up after all, and next time from the start.
                self.extensionOwner.defaults.removeObject(forKey: Browser.ownBoxKey(watch.extensionID))
                self.typed = ""
                self.editing = true
                self.focusRequest += 1
            }
        }
    }

    /// The tab is still in front and nothing has changed since ⌘T: the
    /// field still up and empty over it, or, kept down, still down.
    private func stillWatching(_ watch: OwnBoxWatch) -> Bool {
        activeID == watch.tab && typed.isEmpty && editing != watch.trusted
    }

    /// Whether the page's focus is in a box you type into: a text field,
    /// a text area or an editable element, looked for through shadow roots.
    static let ownBox = """
    (function () {
      var el = document.activeElement;
      for (var i = 0; el && el.shadowRoot && el.shadowRoot.activeElement && i < 32; i++) el = el.shadowRoot.activeElement;
      if (!el || el === document.body || el === document.documentElement) return false;
      if (el.disabled || el.readOnly) return false;
      if (el.isContentEditable || el.tagName === 'TEXTAREA') return true;
      if (el.tagName !== 'INPUT') return false;
      return ['', 'text', 'search', 'url', 'email', 'tel', 'number'].indexOf((el.getAttribute('type') || '').toLowerCase()) >= 0;
    })()
    """

    /// New Tab in Group, from a group's heading, as Chrome's: a new tab at
    /// the group's end, in front. With the floating field on, over a page,
    /// the field comes up instead and the tab Return makes goes there (see
    /// open's `loose`). Never private: a private tab is in no group.
    func newTab(inGroup id: UUID, allowFloating: Bool = true) {
        if privateWindow { newShyTab(); return }
        guard prefs.usesTabGroups, !websitePopup, let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        if allowFloating, let here = active, !here.shy, prefs.floatingNewTab, !here.isBlank, !peekInFront {
            var extensionPage = false
            if #available(macOS 15.4, *) {
                extensionPage = extensionOwner.newTabPage != nil || extensionOwner.newTabUnaskedAsker != nil
            }
            if !extensionPage {
                // Never private: a private tab is in no group.
                if !launching { launch(mayBePrivate: false) }
                if launching {
                    launchGroup = id
                    return
                }
            }
        }
        tabGroups[index].collapsed = false
        let tab: Tab
        if #available(macOS 15.4, *), let page = extensionOwner.newTabPage {
            tab = open(page, foreground: true)
            tab.groupID = id
            let row = tabs.filter { $0.id != tab.id }
            var placed = row
            placed.insert(tab, at: endOfGroup(id, in: row))
            tabs = placed
            // The field over the extension's page takes the keys (#1627),
            // unless that page focused a box of its own last time.
            editing = coverExtensionNewTab(tab)
        } else {
            tab = Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
            prepare(tab)
            tab.groupID = id
            tabs.insert(tab, at: endOfGroup(id, in: tabs))
            leaving()
            activeID = tab.id
            editing = false
        }
        summoning = false
        typed = ""
        focusRequest += 1
        writeSession(now: true)
        if #available(macOS 15.4, *) { extensionOwner.offerNewTabPage(into: tab) }
    }

    /// Just after a group's last tab in `row`, a pair's later page included.
    func endOfGroup(_ id: UUID, in row: [Tab]) -> Int {
        row.lastIndex { $0.pin == nil && $0.groupID == id }.map { $0 + 1 }
            ?? row.firstIndex { $0.pin == nil } ?? row.count
    }

    /// A new tab given an extension's new tab page, whether blank or showing
    /// another extension's: the page needs a view built from that
    /// extension's configuration, so it is a new tab in the old one's place.
    func replaceNewTab(_ tab: Tab, with url: URL) {
        guard !privateWindow else { return }
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let url = Browser.page(url)
        let page = Tab(services: pageServices, configuration: pageServices.extensions.configuration(for: url, profileID: profileID) ?? pageServices.configuration(space: spaceID))
        prepare(page)
        page.groupID = tab.groupID
        replaceSplitMember(tab.id, with: page.id)
        tabs[index] = page
        page.go(to: url)
        if activeID == tab.id { activeID = page.id; editing = false }
    }
}
