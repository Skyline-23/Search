import AppKit

extension Browser {
    func searchURL(for text: String) -> URL? {
        Engine.url(for: text, template: prefs.engine.template(custom: prefs.customEngine))
    }

    /// `site`: the one picked in the address field, given by that field
    /// alone. A tab's own editor, Paste and Go and the launcher show none,
    /// so their words go where they always did (#2771).
    func destination(for typed: String, site: SearchSite? = nil) -> URL? {
        if let site { return site.url(for: typed) }
        if let url = Address.file(from: typed) ?? Address.url(from: typed) { return url }
        if let (keyword, rest) = Keyword.match(typed, in: prefs.keywords),
           let url = Engine.url(for: rest, template: keyword.template) {
            return url
        }
        return searchURL(for: typed)
    }

    /// The site the list offers to search, for what has been typed so far
    /// (Settings › General › Search a site from the address field).
    var siteOffer: SearchSite? {
        get { typing.siteOffer }
        set { if typing.siteOffer != newValue { typing.siteOffer = newValue } }
    }

    /// What is in the field. Every change re-reads the history, because the
    /// list under the field and the grey ending inside it are both just
    /// answers to this string.
    ///
    /// It and what answers it live apart, in `typing`, watched by the field
    /// and its list alone: published here, every key typed drew the whole
    /// window again — every row, every pin — and the menu bar with it.
    var typed: String {
        get { typing.typed }
        set { typing.typed = newValue; guess(); warmBlank() }
    }

    /// What the field is offering, best first.
    var offers: [Suggestion] {
        get { typing.offers }
        set { if typing.offers != newValue { typing.offers = newValue } }
    }
    /// The rest of the best match, drawn grey after the caret. Tab takes it.
    var ending: String? {
        get { typing.ending }
        set { if typing.ending != newValue { typing.ending = newValue } }
    }
    /// Which row the arrow keys have walked to, if any.
    var picked: Int? {
        get { typing.picked }
        set {
            // Walked to, or let go of: the field shows the row again.
            if typing.pickedByTyping { typing.pickedByTyping = false }
            if typing.picked != newValue { typing.picked = newValue }
        }
    }
    var blankTabPickedByDefault: Bool {
        launching && typing.pickedByTyping && picked == 0 && offers.first?.kind == .command(.openBlankTab)
    }

    var fieldShowing: Bool { editing || active?.isBlank ?? true }
    /// The field is up over a page, centred on the whole window (Settings ›
    /// The field in the middle of the window, idea 753): drawn by the
    /// window rather than by the page's pane.
    var fieldOnWindow: Bool {
        prefs.fieldOnWindow && editing && !editingInline && active.map { !$0.isBlank } ?? false
    }
    /// An empty tab can also use the window's centre. An empty side of a
    /// split keeps its own field so it is clear where typing will open a page.
    var windowBlankID: Tab.ID? {
        guard prefs.fieldOnWindow, spaceMotion.pageAhead != nil || activeSplit == nil,
              let tab = spaceMotion.pageAhead ?? active, tab.isBlank else { return nil }
        return tab.id
    }
    /// The field is up over a peek: the window draws it, above the peek panel,
    /// rather than the page's pane, which the panel covers (see Peek.swift).
    var fieldOverPeek: Bool {
        editing && !editingInline && peekInFront && active.map { !$0.isBlank } ?? false
    }

    var editingInline: Bool { editing && inlineEdit }

    /// What Return in the field will do, which the field says with its
    /// placeholder and a mark before the words: ⌘T, ⌘L and ⌘K raise one field
    /// that looked the same for all three.
    enum FieldMode: Equatable {
        /// A blank tab's own field: there is no other page to keep.
        case blank
        /// ⌘T's floating field: a tab that doesn't exist yet.
        case newTab
        /// ⌘L over a page: that page goes somewhere else.
        case thisTab
        /// ⌘K: a page already open.
        case switcher
    }

    var fieldMode: FieldMode {
        if summoning { return .switcher }
        if launching { return .newTab }
        if editing, active?.isBlank == false { return .thisTab }
        return .blank
    }

    /// Typed plus whatever the field is quietly finishing for you.
    var completed: String {
        if let picked, offers.indices.contains(picked), !typing.pickedByTyping { return offers[picked].key }
        return typed + (ending ?? "")
    }

    /// Put the cursor back in the field, from wherever asked.
    func askFocus() { focusRequest += 1 }

    /// A key typed between ⌘T and the field taking the keys, kept for it.
    ///
    /// The field comes a turn or two of the run loop after it is asked for —
    /// later still with Split View, where it waits for the stage to say where
    /// the page is — and a hand already typing got there first: the first
    /// letter or two went to the page being left, or nowhere. Held for half
    /// a second at most, and only typing: a key with ⌘ or ⌃ is a shortcut.
    func holdKey(_ event: NSEvent) -> Bool {
        guard let asked = typing.focusAsked, CACurrentMediaTime() - asked < 0.5,
              fieldShowing, editingTab == nil,
              event.modifierFlags.intersection([.command, .control]).isEmpty
        else { return false }
        if typing.heldKeys.isEmpty {
            // The field never came: what was typed goes where it would have.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, !self.typing.heldKeys.isEmpty else { return }
                self.typing.focusAsked = nil
                self.letGo(in: event.window)
            }
        }
        typing.heldKeys.append(event)
        return true
    }

    /// The field has the keys: what was held goes to it, in order.
    func fieldFocused(in window: NSWindow) {
        typing.focusAsked = nil
        letGo(in: window)
    }

    private func letGo(in window: NSWindow?) {
        let held = typing.heldKeys
        typing.heldKeys = []
        // Straight to the window, which hands a key to whatever has the
        // keys: not back through the app, whose monitor would hold it again.
        for event in held { window?.sendEvent(event) }
    }
}
