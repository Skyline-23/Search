import Combine
import AppKit
import WebKit

extension Browser {
    /// Something in the column being typed into: a row's address, or a
    /// group's or folder's name (a new one's arrives ready to be typed).
    /// The folded column stays out over the page while it is, wherever the
    /// pointer goes: going, it would take the field and its keys along.
    var namingInColumn: Bool { editingTab != nil || editingGroupID != nil || editingPinFolder != nil }

    /// A click on the tab you're on does nothing: Settings' switch is on and
    /// the address bar it needs is in sight. Not in the column of icons,
    /// which has no address bar (Side.swift draws it with the titles).
    var clickKeepsTabName: Bool { prefs.tabClickKeepsName && prefs.addressLine && !prefs.iconColumn }

    /// A double-click on a tab renames it (Settings › Tabs › Double click to
    /// rename).
    var clickRenamesTab: Bool { prefs.tabClickRenames && !prefs.iconColumn }

    /// A click on the tab you're on, from its row, its tab across the top or
    /// its half of a split; `clicks`, AppKit's count for it (TabClick.clicks).
    /// Its address, as beginTabEdit opens it. With Double click to rename
    /// on, the click waits out the double-click time first, and a second
    /// click renames the tab instead, the first having opened nothing.
    func clickedTabOnScreen(_ tab: Tab, clicks: Int) {
        guard !retired else { return }
        tabEditor.pendingClick = nil
        guard clickRenamesTab, renamesInPlace(tab) else { return beginTabEdit(tab) }
        if clicks >= 2 { return beginTabRename(tab) }
        tabEditor.pendingClick = Just(())
            .delay(for: .seconds(NSEvent.doubleClickInterval), scheduler: DispatchQueue.main)
            .sink { [weak self, weak tab] in
                guard let self, let tab, !self.retired else { return }
                self.tabEditor.pendingClick = nil
                // Gone to another tab meanwhile, or into ⌘L's field: the click
                // is spent.
                guard self.active?.id == tab.id, self.editingTab == nil, !self.editing else { return }
                self.beginTabEdit(tab)
            }
    }

    /// `card`: nil for a click on the tab, which follows the setting.
    func beginTabEdit(_ tab: Tab, card: Bool? = nil) {
        typing.tabQuery.cancel()
        // The tab you're on clicked while its video is full screen in a
        // Space of its own: all this window has of it is WebKit's
        // placeholder, so the video comes front (FullScreenReturn.swift).
        if card == nil, windows.fullScreenReturn.front(tab) { return }
        // A click, with the address already in sight in its bar: the tab
        // keeps its name (Settings › Tabs › Clicking the tab you're on keeps
        // its name). Site Information… and ⌘L still open it.
        if card == nil, clickKeepsTabName { return }
        // The column of icons has no row to type in: the field over the
        // page, with the address in it, as ⌘L brings it.
        guard let url = tab.shownURL, !prefs.iconColumn else {
            edit()
            return
        }
        renamingTab = false
        tabDraft = Address.editable(url)
        tabEditor.original = tabDraft
        tabOffers = []
        tabPicked = nil
        tabEditor.useCard = card ?? !prefs.tabClickAddressOnly
        editingTab = tab.id
    }

    /// Typed into the field in the tab: its list, and the rest of the
    /// address the field completes to, if any.
    func tabTyped(_ text: String) -> String? {
        typing.tabQuery.cancel()
        tabPicked = nil
        let words = text.trimmingCharacters(in: .whitespaces)
        guard editingTab != nil, !renamingTab, !words.isEmpty, text != tabEditor.original else {
            tabOffers = []
            return nil
        }
        let (offers, ending) = placeOffers(for: text)
        tabOffers = offers
        return ending
    }

    /// ↓ and ↑ in the tab's field, off either end and back to what was typed.
    func walkTab(_ step: Int) {
        typing.tabQuery.resolve()
        guard !tabOffers.isEmpty else { return }
        switch tabPicked {
        case nil: tabPicked = step > 0 ? 0 : tabOffers.count - 1
        case let here?:
            let next = here + step
            tabPicked = (next < 0 || next >= tabOffers.count) ? nil : next
        }
    }

    /// A row of the tab's list, clicked or walked to and Return pressed.
    func takeTabOffer(_ offer: Suggestion) {
        guard let id = editingTab, let tab = tabs.first(where: { $0.id == id }) else { return }
        cancelTabEdit()
        if case .command(let command) = offer.kind {
            command.run(on: self)
        } else if let open = offer.tab, let other = tabs.first(where: { $0.id == open }) {
            select(other, taking: true)
        } else {
            tab.go(to: offer.url)
        }
    }

    /// Rename. The name the tab is wearing arrives selected, so typing
    /// replaces it; emptying the field gives the page its own title back.
    func beginTabRename(_ tab: Tab) {
        typing.tabQuery.cancel()
        // A pinned square or the column of icons has no title to type
        // over: the field never came, and the edit stayed open, unseen,
        // until Escape (#1354). The name is asked for in a small sheet, as
        // a bookmark's is.
        guard renamesInPlace(tab) else {
            cancelTabEdit()
            let shown = tab.label
            let questions = windows.questions
            let choice = questions.name("Rename Tab", detail: "Without a name, the tab shows its page's title.",
                                        placeholder: tab.title, initial: shown, confirm: "Rename", empty: true)
            questions.replies.observe(choice) { answer in
                answer.sink { [weak self, weak tab] typed in
                    guard let self, let tab else { return }
                    // Rename pressed on the title as it came: still no name (see commitTabEdit).
                    if tab.name == nil, typed == shown.trimmingCharacters(in: .whitespacesAndNewlines) { return }
                    tab.name = typed.isEmpty ? nil : typed
                    self.writeSession(now: true)
                }
            }
            return
        }
        renamingTab = true
        tabDraft = tab.label
        tabEditor.original = tab.label
        editingTab = tab.id
    }

    /// Whether the tab is drawn with its title, where Rename can be typed:
    /// a row of the column, or a tab across the top. Not a pinned square,
    /// nor any tab in the column of icons.
    func renamesInPlace(_ tab: Tab) -> Bool {
        guard prefs.sidebar else { return true }
        if prefs.iconColumn { return false }
        return tab.pin == nil || pinnedAsRow(tab)
    }

    /// `aside`: ⌘Return, as in ⌘L's field: the place opens in a new tab and
    /// the tab being edited keeps its page, behind unless `front` (⇧⌘Return)
    /// (#2142).
    func commitTabEdit(address: URL? = nil, aside: Bool = false, front: Bool = false) {
        if address == nil { typing.tabQuery.resolve() } else { typing.tabQuery.cancel() }
        guard let id = editingTab, let tab = tabs.first(where: { $0.id == id }) else { return }
        if renamingTab {
            guard address == nil else { return }
            let typed = tabDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            // A tab with no name of its own, its page's title left as it
            // was: still no name, so it goes on following its page (#1354 —
            // an edit ended before anything was typed kept the title it was
            // showing as the tab's name for good).
            if tab.name == nil, typed == tabEditor.original.trimmingCharacters(in: .whitespacesAndNewlines) {
                cancelTabEdit()
                return
            }
            tab.name = typed.isEmpty ? nil : typed
            cancelTabEdit()
            writeSession(now: true)
            return
        }
        if address == nil, let picked = tabPicked, tabOffers.indices.contains(picked) {
            let offer = tabOffers[picked]
            if aside, offer.tab == nil, !offer.kind.isCommand {
                cancelTabEdit()
                open(offer.url, foreground: front, from: tab, mayWait: true)
                return
            }
            takeTabOffer(offer)
            return
        }
        guard let url = address ?? destination(for: tabDraft) else {
            // Stay put and say so, rather than quietly throwing the edit away.
            refusals += 1
            return
        }
        editingTab = nil
        tabOffers = []
        tabPicked = nil
        if aside {
            tabDraft = ""
            open(url, foreground: front, from: tab, mayWait: true)
            return
        }
        tab.go(to: url)
    }

    func cancelTabEdit() {
        typing.tabQuery.cancel()
        editingTab = nil
        renamingTab = false
        tabDraft = ""
        tabOffers = []
        tabPicked = nil
    }

    /// A click somewhere else — the page, the column below, the rest of the
    /// strip — while a tab's address or name is being edited in the tab: what
    /// was typed is kept, as Return keeps it. An address left as it was loads
    /// nothing again, and a field left empty is let go.
    /// The same, from the field made for `tab`'s edit: nothing once
    /// another tab's edit has begun.
    func finishTabEdit(of tab: Tab.ID?) {
        guard editingTab == tab else { return }
        finishTabEdit()
    }

    func finishTabEdit() {
        guard let id = editingTab, let tab = tabs.first(where: { $0.id == id }) else { return }
        if renamingTab {
            commitTabEdit()
            return
        }
        let draft = tabDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.isEmpty || tab.address.map({ Address.editable($0) == draft }) == true
            || destination(for: draft) == nil {
            cancelTabEdit()
            return
        }
        commitTabEdit()
    }
}
