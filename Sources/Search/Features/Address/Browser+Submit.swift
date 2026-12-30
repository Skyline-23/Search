import AppKit

extension Browser {
    // MARK: - the address field

    func openBlankTabFromMenu() {
        if let group = launchGroup {
            newTab(inGroup: group, allowFloating: false)
        } else {
            newTab()
        }
    }

    /// The address bar kept in sight (Settings › Always show the address
    /// bar) is on screen: in the row above the page, which stays with the
    /// column folded away, or at the top of the column or before the tabs
    /// across the top while they are out. Not while a page fills the screen,
    /// nor in a column of icons, which has no room for it.
    var addressLineInSight: Bool {
        guard prefs.addressLine, !frontFillsHere else { return false }
        if prefs.toolbar { return true }
        if folded { return false }
        return !prefs.iconColumn
    }

    /// ⌘L selects the current address. With the bar on screen it gets
    /// the keys unless the floating field was chosen in Settings (#2200).
    /// A click in the bar edits there, including when it is over the page.
    func edit(inAddressLine: Bool = false, floating: Bool = false) {
        inlineEdit = !floating && (inAddressLine || (addressLineInSight && !prefs.floatingAddressOnCommand))
        // Again while it is up over the page: put away, as Escape would.
        if editing, !summoning, !launching, active?.isBlank == false {
            putAway()
            return
        }
        // From ⌘T or ⌘K, what was typed stays, for this page now.
        let words = wordsToCarry
        summoning = false
        launching = false
        // A peek in front is the page being read: its address, not the
        // one of the tab underneath (idea 691). Words brought along go to it
        // too: they took the tab underneath somewhere else, out of sight.
        let peek = peekInFront && addressForField(inPeek: true) != nil
        typed = words ?? shownAddress(inPeek: peek)
        editing = true
        editingPeek = peek
        focusRequest += 1
    }

    func dismiss() {
        typing.query.cancel()
        summoning = false
        cycling = false
        // The floating new tab was never a tab: nothing is left behind but
        // what was typed, for the next ⌘T to carry on with.
        if launching {
            typing.draft = typed
            typing.draftIsPrivate = active?.shy == true
            launching = false
            siteChip = nil
            editing = false
            typed = ""
            return
        }
        // Esc with a site in the field: the site goes, the field stays.
        if siteChip != nil {
            siteChip = nil
            return
        }
        // Esc on the empty page of a pair: the page isn't wanted after all.
        if let tab = active, tab.isBlank, split(for: tab) != nil {
            editing = false
            typed = ""
            close(tab)
            return
        }
        // The bar's field over a blank tab (⌘L, a click there): the tab's
        // own field in the middle comes back, empty, as it was.
        if inlineEdit, active?.isBlank == true {
            editing = false
            typed = ""
            focusRequest += 1
            return
        }
        // A blank tab has nothing behind the field to go back to.
        guard active?.isBlank == false else { return }
        editing = false
        typed = ""
    }

    /// Shift-Return, once Settings › Browsing › Shift-Return searches with
    /// has an engine (#848): exactly what was typed, searched there. The
    /// row picked, the ending offered, a site in the field and a site
    /// shortcut are all passed over — the words go as they are, the way a
    /// search for an address someone typed would. False, with none chosen,
    /// leaves the key to Return.
    @discardableResult
    func submitToShiftEngine() -> Bool {
        guard let engine = prefs.shiftEngine else { return false }
        guard let url = Engine.url(for: typed, template: engine.template(custom: prefs.shiftCustom)) else {
            refusals += 1
            return true
        }
        let fromSwitcher = summoning && active?.isBlank == false
        summoning = false
        siteChip = nil
        picked = nil
        // Where Return goes from this field: a tab of its own, the peek or
        // the page in front.
        goFromField(to: url, fromSwitcher: fromSwitcher, aside: false, front: false, typedAddress: false)
        return true
    }

    /// Return. A row picked from the list wins; otherwise what the field was
    /// finishing for you wins; otherwise what you actually typed. If none of
    /// those is a place, nothing happens and the field says so.
    ///
    /// `aside`: ⌘Return, as in Safari. The place opens in a new tab and the
    /// tab you were on is left as it was, behind it unless `front` (⇧⌘Return)
    /// asks to go there.
    func submit(aside: Bool = false, front: Bool = false) {
        typing.query.resolve()
        // ⌘Return in ⌘T's floating field: exactly what is in the field, in a
        // tab of its own as Return would, no row of the list and no grey
        // ending taken (#2308). An ending accepted with Tab is in the field.
        if aside, launching, !summoning, siteChip == nil {
            let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let url = destination(for: text) else {
                refusals += 1
                return
            }
            picked = nil
            if let page = InternalPage(url: url) {
                show(page)
                return
            }
            let address = Address.url(from: text) != nil
            goFromField(to: url, fromSwitcher: false, aside: false, front: true, typedAddress: address,
                        guessed: address && !text.contains("://"))
            return
        }
        // With a site in ⌘T's field, ⌘Return and ⇧⌘Return are Return: the tab
        // is new either way. Taken as a link opened from the page underneath,
        // it stayed behind that page, in its group.
        let aside = aside && !(launching && siteChip != nil)
        // Words given to ⌘K over a page go to a new tab (see switcherFallback).
        let fromSwitcher = summoning && active?.isBlank == false
        // A page already open is switched to, not opened again.
        if let picked, offers.indices.contains(picked),
           let id = offers[picked].tab,
           let tab = tabs.first(where: { $0.id == id }) {
            summoning = false
            // From the empty page of a pair: that tab comes into the pair.
            if let blank = active, blank.isBlank, split(for: blank) != nil, !aside,
               tab.shy == blank.shy, split(for: tab)?.contains(blank.id) != true {
                fill(blank, with: tab)
                return
            }
            select(tab, taking: true)
            editing = false
            typed = ""
            return
        }

        // The switcher proposes nothing but pages you have open. It still has
        // to accept an address typed into it, though — the two fields look
        // alike, and a Return that quietly does nothing is the worst answer
        // either of them could give.
        if summoning {
            summoning = false
            guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else {
                editing = false
                return
            }
        }

        // The row the arrow keys chose, or else the top one: a command is
        // only ever on top, and there it is what Return does. Walked past,
        // Return goes where it always went.
        let chosen = (picked.flatMap { offers.indices.contains($0) ? offers[$0] : nil }) ?? offers.first
        if case .command(let command) = chosen?.kind {
            if command == .openBlankTab, aside { return }
            command.run(on: self)
            editing = false
            typed = ""
            picked = nil
            return
        }

        // vnc://, ssh://, an app's own link: typed for the app that opens
        // it, as Safari does (#1473), not searched for.
        if picked == nil, ending == nil, siteChip == nil, let url = Address.otherApp(from: typed, opener: routes.handler(for:)) {
            if Store.testing { windows.linkProbe.handedOff.append("\(url.scheme ?? ""): typed") } else { routes.open(url) }
            editing = false
            typed = ""
            return
        }

        let target: URL?
        if let picked, offers.indices.contains(picked) {
            target = offers[picked].url
        } else if ending != nil {
            target = History.finishedPlace(completed, among: offers) ?? Address.url(from: completed)
        } else {
            target = destination(for: typed, site: siteChip)
        }

        guard let url = target else {
            refusals += 1
            return
        }
        // search://settings and the rest: the page's own tab, one of each.
        if let page = InternalPage(url: url) {
            show(page)
            picked = nil
            return
        }
        // An address typed (or finished from what was typed), not a search:
        // kept under the name it was typed by if the site sends you elsewhere.
        let typedAddress = picked == nil && (ending != nil || Address.url(from: typed) != nil)
        // Typed as it is, with no scheme, and nothing picked or finished
        // from the list: the field's guess at an address, not one you
        // confirmed. If it can't be found, it isn't tried again by itself
        // unless you have been there before (DNSRetry).
        let guessed = picked == nil && ending == nil && siteChip == nil
            && !typed.contains("://") && Address.url(from: typed) != nil
        goFromField(to: url, fromSwitcher: fromSwitcher, aside: aside, front: front, typedAddress: typedAddress, guessed: guessed)
    }

    /// An explicit address skips draft completion, commands and site searches,
    /// but goes where Return would send an address from this field.
    func submit(address: URL) {
        typing.query.cancel()
        let fromSwitcher = summoning && active?.isBlank == false
        summoning = false
        goFromField(to: address, fromSwitcher: fromSwitcher, aside: false, front: false, typedAddress: true)
    }

    func goFromField(to url: URL, fromSwitcher: Bool, aside: Bool, front: Bool, typedAddress: Bool, guessed: Bool = false) {
        var going: Tab?
        if launching || fromSwitcher, !aside {
            // The floating new tab: what was typed gets a tab of its own, and
            // the page the field was raised over stays as it was. The same for
            // ⌘K, whose field looks no different.
            going = open(url, foreground: true, from: active, loose: true)
        } else if aside {
            // Opened behind the page by hand, as a ⌘-clicked link is: it may
            // wait to load (Settings › Tabs › Load background tabs…).
            going = open(url, foreground: front, from: active, mayWait: true)
        } else if editingPeek, peekInFront, let peek = peekTab {
            peek.go(to: url)
        } else {
            going = active ?? tabs.first
            going?.go(to: url)
        }
        if let going {
            going.typedAddress = typedAddress && !going.shy && !going.bench ? (url, Date(), nil) : nil
        }
        if guessed, let going { going.dnsRetry.typedGuess(url) }
        going?.httpsGuess = guessed && url.scheme == "https" ? url : nil
        editing = false
        typed = ""
    }
}
