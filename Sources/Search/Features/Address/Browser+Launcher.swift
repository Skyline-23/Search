import AppKit

extension Browser {
    /// ⌘T, the + button and the menu. With the floating field turned on and
    /// a page in front, the field comes up over that page instead of a blank
    /// tab: the tab is made by Return, not by asking for one. Anywhere else
    /// — a blank tab already in front, an extension's new tab page you
    /// chose, or one still to be asked about, whose page needs the tab to
    /// show in — it is an ordinary new tab. From a private tab the field
    /// still comes up for one to be asked about: a private new tab never
    /// asks.
    ///
    /// With Settings › Tabs › New tabs are private, a new tab asked for by
    /// hand is private: ⌘T and the + buttons come here, a double-click on
    /// the row and the command list go to newTabByHand(), ⌘N to
    /// Browsers.newWindow(). New Tab in Group passes `mayBePrivate: false`,
    /// as a private tab can't be in a group. newTab() itself stays regular:
    /// it also makes the blank left when a window's last tab closes.
    func launch(mayBePrivate: Bool = true) {
        // The floating field's Return would open a regular tab, so from a
        // regular tab ⌘T opens a private one straight away.
        if mayBePrivate, prefs.newTabsArePrivate, !launching, active?.shy != true {
            launchPrivate()
            return
        }
        comeBackIfShut()
        // Again while it is up: put away, as the key that raised it, the way
        // Spotlight's does. What was typed waits for the next ⌘T (see
        // dismiss()). It used to stay up with what was typed cleared.
        if launching { putAway(); return }
        guard prefs.floatingNewTab, let tab = active, !tab.isBlank, !peekInFront else {
            newTab()
            return
        }
        if #available(macOS 15.4, *), Extensions.of(profileID).newTabPage != nil || (!tab.shy && Extensions.of(profileID).newTabUnaskedAsker != nil) {
            newTab()
            return
        }
        // From ⌘K or ⌘L the words already typed come along, only where they
        // go changes; or else the words a ⌘T put away was left with, selected
        // whole when the field takes the keys, so typing over them costs nothing.
        // Never words from over a private page to a regular one: they would
        // be on screen there, and asked of the search engine for suggestions
        // (#2771).
        let words = wordsToCarry ?? (typing.draftIsPrivate && !tab.shy ? "" : typing.draft)
        typing.draft = ""
        // Over the page, even from the address line's field (#1374).
        inlineEdit = false
        reviewing = false
        cancelTabEdit()
        summoning = false
        siteChip = nil
        editing = true
        launching = true
        // After launching, so the list it works out is ⌘T's (see guess()).
        typed = words
        focusRequest += 1
    }

    /// ⌘T from a regular tab with New tabs are private: a private tab, in
    /// this window or the private one.
    private func launchPrivate() {
        // Words typed into ⌘K or ⌘L move to the new tab, as they would into
        // ⌘T's floating field.
        let words = wordsToCarry ?? typing.draft
        typing.draft = ""
        if summoning || editing, active?.isBlank == false { putAway() }
        // An empty regular tab in front is replaced, not kept beside the
        // private one: ⌘T never leaves two empty tabs.
        let emptyInFront = active.flatMap { isIdleBlank($0) ? $0 : nil }
        let tab = newShyTab()
        let holder = tabs.contains { $0.id == tab.id } ? self : Browsers.holding(tab)
        if let emptyInFront, holder === self, emptyInFront.id != tab.id { close(emptyInFront) }
        if !words.isEmpty, let holder {
            holder.typed = words
            tab.draft = words
        }
    }

    /// Another tab is in front, however it came there: words typed over a
    /// private page, or in a private new tab, don't stay in the field over a
    /// regular one. Picking a tab always let go of them, but not a page
    /// opening a window in front, nor the only tab moved to another window
    /// or space, which leaves a regular one with the field still up (#2771).
    func leavePrivateWords() {
        guard let front = active else { return }
        let crossed = typing.wordsArePrivate && !front.shy
        typing.wordsArePrivate = front.shy
        if crossed, !typed.isEmpty { typed = "" }
    }

    /// The words in the field now up, for another of its keys to carry on
    /// with: ⌘T, ⌘L and ⌘K change where Return goes, not what was typed.
    /// Never the page's own address, which ⌘L put there and nobody typed.
    var wordsToCarry: String? {
        guard fieldShowing, !typed.trimmingCharacters(in: .whitespaces).isEmpty,
              summoning || launching || typed != shownAddress(inPeek: editingPeek)
        else { return nil }
        return typed
    }

    /// The address ⌘L brings up. Never a name and password written into it:
    /// they would be on screen, and in whatever you copy from there.
    func addressForField(inPeek: Bool) -> URL? {
        let url = inPeek ? peekTab?.shownURL : active?.shownURL
        return url.flatMap(Address.withoutCredentials)
    }

    func shownAddress(inPeek: Bool) -> String {
        addressForField(inPeek: inPeek).map { Address.displayed($0) } ?? ""
    }

    func copiedFieldAddress(_ text: String, selection: NSRange) -> String? {
        guard editing, !launching, !summoning,
              selection.location == 0, selection.length == text.utf16.count,
              let page = addressForField(inPeek: editingPeek),
              text != page.absoluteString, text == Address.displayed(page)
        else { return nil }
        return page.absoluteString
    }

    /// The field raised over a page put away whole, whichever key raised
    /// it, by that key pressed again. A blank tab's field is the tab, and
    /// stays.
    func putAway() {
        if launching { dismiss(); return }
        summoning = false
        cycling = false
        guard active?.isBlank == false else { return }
        editing = false
        typed = ""
    }
}
