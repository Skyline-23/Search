import Combine
import AppKit
import LocalDocuments

extension Browser {
    /// ⌘W closes what is in front: a peek, then a card over the page (What's
    /// New), then the tabs picked in the column, or else the tab. Settings,
    /// History and the rest are tabs of their own, as in Chrome, and ⌘W on
    /// one closes it. Escape puts things away in the same order, so the two
    /// keys agree on what is in front.
    func closeFront() {
        // The Mission Control over the peeks is what is in front: ⌘W puts the
        // view away and leaves the peeks where they were.
        if peekMission { closePeekMission(); return }
        // The floating new tab is the thing in front: ⌘W takes it away and
        // leaves the page under it.
        if launching { dismiss(); return }
        // So is the field ⌘L or ⌘K raised over a page. It looks the same
        // whichever key raised it, and ⌘W closed the page under it unless
        // ⌘T had: a hand that learned ⌘W on one lost a tab to the other two.
        // A blank tab's field is the tab itself, and goes with it as before.
        // With Settings › Tabs › ⌘W closes the tab under the address field,
        // the page goes with its field, as in Safari (#1840).
        if editing, let tab = active, !tab.isBlank {
            resetAddressField()
            if !prefs.closeUnderField { return }
        }
        if peekInFront { dismissPeek() }
        else if closePanel() { return }
        else if !pickedTabs.isEmpty { closePickedTabs() }
        else if let tab = active { closeTab(tab) }
    }

    /// Close Tab as the keys ask for it: ⌘W and the Tab menu's Close Tab. The
    /// cross, a middle click and the row's menu close for real (idea 1412).
    /// Unless asked to close grouped tabs in one press, this puts their
    /// pages away as Arc keeps a folder's tabs (idea 398).
    func closeTab(_ tab: Tab) {
        if putsAway(tab) { putAway(tab) } else { close(tab) }
    }

    /// The window or space that held an unsaved file was removed indirectly.
    func keepMarkdown(_ document: MarkdownDocument, editor: MarkdownEditor?, shy: Bool) {
        let tab = Tab(services: pageServices, shy: shy, configuration: pageServices.configuration(shy: shy, space: spaceID))
        prepare(tab)
        tab.takeMarkdown(document, editor: editor)
        tabs.append(tab)
        select(tab)
        announce("Kept \(document.url.lastPathComponent) open — it has unsaved changes")
    }

    /// ⌘T or ⇧⌘N with every window closed: the menus act on the window
    /// closed last, kept with the app running (#327), and its new tab sat
    /// there unseen until a click on the Dock icon brought the window back.
    /// The window comes back first, as ⌘N brings it (idea 1183).
    ///
    /// The same with the window put away in the Dock: ⌘T went to it there,
    /// its new tab made and its field raised where nothing could be seen,
    /// while ⌘N, ⇧⌘N and ⇧⌘T all brought a window (#2444). Taken out of the
    /// Dock, as Safari does, rather than a second window made beside it.
    func comeBackIfShut() {
        if shut, !isPopup, !tucked {
            windows.show(self)
        } else if !isPopup, let window, window.isMiniaturized {
            window.deminiaturize(nil)
        }
    }

    /// Put Away is offered for a grouped tab with a page to come back to,
    /// even when Close Tab removes the row.
    func canPutAway(_ tab: Tab) -> Bool {
        prefs.usesTabGroups && group(of: tab) != nil && !tab.asleep && !tab.isBlank && !tab.bench
            && tab.address != nil
    }

    /// Going back to the page just put away and pressing ⌘W again closes it
    /// even with the setting off (idea 1189).
    func putsAway(_ tab: Tab) -> Bool {
        !prefs.closesGroupedTabs && canPutAway(tab)
            && !(tab.putAwayAt.map { Browser.samePage($0, tab.address) } ?? false)
    }

    /// Whether Close Tab from a tab's menu would do anything. A loose or
    /// grouped tab always closes; a pin is only put down (see `close(_:)`), so
    /// once it — and its pinned split partner, if any — is already asleep and at
    /// its resting address, there is nothing left to put down (#1914, #1050).
    func canClose(_ tab: Tab) -> Bool {
        guard tab.pin != nil else { return true }
        let members = pinnedPair(of: tab)
            .map { pair in tabs.filter { pair.contains($0.id) } }
            ?? [tab]
        return members.contains { each in
            if !each.asleep { return true }
            guard prefs.pinsGoHome || prefs.pinsPeek, let home = each.home else { return false }
            return !Browser.samePage(home, each.address)
        }
    }

    /// A grouped tab's page let go where it stands, as a pin is put down:
    /// out of its pair, if it was in one, the row left in the group, and you
    /// on whatever you were looking at before. It comes back at the address
    /// it had: a tab in a group keeps no page of its own to go home to, as a
    /// pin does, so this is where it was, not where it was when grouped.
    func putAway(_ tab: Tab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        guard tab.reviewMarkdownChanges() else { return }
        // Its page goes, and its peek, hidden or not, with it.
        closePeek(for: tab)
        leaveSplit(tab, inRow: true)
        prompts.heldDialogs.removeValue(forKey: tab.id)?.forEach { $0.dismiss() }
        dropQuestions(for: tab.id)
        dropCertificateAsks(for: tab.id)
        forgetCertificates(for: tab.id)
        if floating == tab.id { land(covering: false) }
        if pictured == tab.id { pictured = nil }
        tab.putAwayAt = tab.address
        tab.rest()
        if activeID == tab.id { leave(tab) }
        writeSession(now: true)
    }

    /// Off a pin or a grouped tab just put away, onto the tab looked at last.
    /// Ordinary tabs first. Falling back to the most recent tab of any kind
    /// meant closing one pin landed you on another pin, and ⌘W bounced
    /// between the two instead of getting you out of them. With Settings ›
    /// Tabs › Closing a tab goes back to the one before, the tab viewed
    /// before this one, pin or not, as closing any other tab goes back: two
    /// pins open, closing one landed on a new tab rather than the other pin
    /// (idea 1063). Never one put down: that is the bounce. Put Tab to Sleep
    /// leaves the tab in front the same way (Sleep.swift).
    func leave(_ tab: Tab) {
        let others = tabs.filter { $0.id != tab.id && !$0.asleep }
        if prefs.closeGoesBack,
           let id = tabSwitcher.lastLeft(among: Set(others.filter(standsInRow).map(\.id)), other: tab.id),
           let back = others.first(where: { $0.id == id }) {
            select(back)
            return
        }
        let loose = others.filter { $0.pin == nil }
        if let back = (loose.isEmpty ? others : loose).max(by: { $0.touched < $1.touched }) {
            select(back)
        } else {
            let fresh = newTab()
            fresh.leftByLastClose = prefs.floatingNewTab && fresh.isBlank
        }
    }

    /// ⇧⌘W: the whole window, its tabs with it, as the red button closes it.
    func closeWindow() {
        if toLittle("file.closeWindow") { return }
        window?.performClose(nil)
    }

    /// The panel over the page put away, if one is up — for ⌘W and Escape
    /// both. Whether there was one.
    func closePanel() -> Bool {
        // Settings, History and the rest are tabs now (InternalPages.swift):
        // ⌘W closes them as it closes any tab, and Escape leaves them be.
        if newsShowing { newsShowing = false }
        else if iphoneAsking { iphoneAsking = false }
        else { return false }
        return true
    }

    /// ⌘W, or the cross on the tab. Closing the last one leaves a blank tab
    /// behind; closing that blank tab closes the window.
    /// Settings › Tabs › Swipe back closes a tab a link opened: on a tab a
    /// page opened (a target="_blank" link, window.open), back from the page
    /// it opened on is back to before it existed, so a swipe there closes it
    /// and lands on the tab viewed before, as a small window's swipe closes
    /// the window (see PageView.canLeave). Not on a pin, a sized pop-up, a
    /// coding agent's tab, or a page in another kind of window, whose own
    /// leave, if any, is set by that window. Set each time the tab is
    /// prepared, so a tab moved to another window closes in that one.
    func armSwipeClose(_ tab: Tab) {
        // A small window's page: the window sets its own (Little.swift).
        guard windows.littleWindows.holding(tab.id) == nil else { return }
        guard prefs.swipeBackCloses, !websitePopup, !isPopup,
              tab.opener != nil, tab.pin == nil, !tab.popup, !tab.agent, !tab.bench else {
            tab.leave = nil
            return
        }
        tab.leave = tab.firstPageBack.sink { [weak self, weak tab] in
            guard let self, let tab, tab.pin == nil, tabs.contains(where: { $0 === tab }) else { return }
            close(tab, goingBack: true)
        }
    }

    /// The switch flipped: every tab already open follows it.
    func armSwipeCloseEverywhere() {
        for tab in tabs { armSwipeClose(tab) }
        for state in parked.values { for tab in state.tabs { armSwipeClose(tab) } }
    }

    /// `goingBack`: lands on the tab viewed before this one whatever Settings
    /// says, as a swipe back that closes a link's tab means to.
    func close(_ tab: Tab, goingBack: Bool = false) {
        guard tab.reviewMarkdownChanges() else { return }
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        if privateWindow && tabs.count == 1 { window?.close(); return }
        // Its peek, hidden or not, goes with it.
        closePeek(for: tab)
        let pair = split(for: tab)
        let partner = pair.flatMap { pair in tabs.first { $0.id == pair.partner(of: tab.id) } }
        // A pin pinned with its pair stays in it (see pin): the pair is
        // put down whole, below.
        let together = pinnedPair(of: tab)
        if together == nil { leaveSplit(tab) }
        prompts.heldDialogs.removeValue(forKey: tab.id)?.forEach { $0.dismiss() }
        dropQuestions(for: tab.id)
        dropCertificateAsks(for: tab.id)
        forgetCertificates(for: tab.id)

        // A tab whose page is out in the little window takes the window with
        // it. Left alone, the window would go on holding a page belonging to a
        // tab that no longer exists.
        if floating == tab.id { land(covering: false) }
        if pictured == tab.id { pictured = nil }

        // A pinned tab is not closed by ⌘W — it is put down. The letter keeps
        // its place and the page is let go. If it was on screen, you land on
        // whatever you were looking at before. Only Unpin takes it out of the row.
        if tab.pin != nil {
            // Put down is also gone home with Settings › Tabs › Pins stay on
            // their site, as Arc's pins are: the pin wakes on the page it was
            // pinned at, not wherever its links had taken it.
            let going = together.map { pair in tabs.filter { pair.contains($0.id) } } ?? [tab]
            let activePin = going.first { $0.id == activeID }
            for each in going {
                let home = prefs.pinsGoHome || prefs.pinsPeek ? each.home : nil
                // A pin on an extension's page has that extension's
                // configuration, and a website stays blank in a web view
                // created with it. If the pin goes back to a website, give it
                // the normal configuration for its next web view.
                // (The opposite case is Tab.useExtensionConfiguration.)
                let here = each.built?.url ?? each.address
                let leavesExtension = here.flatMap(Browser.extensionHost(of:)) != nil
                    && home.map { Browser.extensionHost(of: $0) == nil } == true
                each.rest(at: home, websiteConfiguration: leavesExtension ? websiteConfiguration(for: each) : nil)
            }
            if let activePin { leave(activePin) }
            writeSession(now: true)
            return
        }

        // A panel of its own goes with it, kept behind or up (idea 643).
        if case .page(_, _, let bound?) = sidePanel, bound == tab.id { closeSidePanel() }
        else { pageServices.panels.unbind(tab.id, in: self) }

        if tabs.count == 1 {
            if tab.isBlank {
                closeEmptyWindow(tab)
            } else if closesWindow(withPage: tab) {
                // Settings › Tabs › Close the window with its last page
                // (#1839): the window goes with its page, kept for ⇧⌘T as
                // any window closed is.
                window?.performClose(nil)
            } else {
                let fresh = Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
                fresh.leftByLastClose = prefs.floatingNewTab
                remember(tab, at: 0)
                tab.close()
                adopt(fresh)
                tabs = [fresh]
                activeID = fresh.id
                typed = ""
                removeEmptyGroup(tab.groupID)
            }
            return
        }

        // The last tab that isn't a pin, on screen, with only pins left
        // beside it: with Settings › Tabs › Leave a new tab when the last
        // tab closes, the same as the only tab. Landing on its neighbour
        // takes you into a pin you had not asked for, and wakes it if it was
        // asleep. The pins stay where they are; a new tab takes this one's
        // place. Off, the neighbour is picked as before (#537).
        //
        // Tabs in groups are kept as pins are, as Arc keeps its folders: the
        // last loose tab closed beside them leaves a new tab too, switch or
        // no switch. Its neighbour was a page out of a folder, the folder
        // opened for it, and ⌘T then floated its field over that page
        // rather than giving a new tab. An empty tab closed
        // there stays: it is already the new tab closing it would leave, and
        // the window, holding the groups, stays open.
        let kept: (Tab) -> Bool = { $0.pin != nil || self.group(of: $0) != nil }
        let besideGroups = tabs.contains { $0.id != tab.id && $0.pin == nil && self.group(of: $0) != nil }
        // An empty tab closed beside a pin still open (⌘T over the pin, then
        // ⌘W) goes back to that pin, as before, rather than closing the window:
        // it isn't a page, and the pin is where you were (#1577). Closing the
        // last real page still leaves a new tab, and with only pins put down
        // beside it, it closes the window below (#1480). With Settings › Tabs
        // › Closing a tab goes back to the one before, a page closed goes
        // back to the pin still open that was viewed before it, as any
        // other tab closed goes back (#1767).
        let onlyPinsBeside = !tabs.contains { $0.id != tab.id && $0.pin == nil }
        let cameFromPin = prefs.closeGoesBack && tabBefore(tab, awake: true)?.pin != nil
        // Pins a window leaves out are not there to go back to: its last
        // page leaves a new tab, and its last new tab closes it, as the
        // only tab of a window does (see Pinless.swift).
        let backToPin = (tab.isBlank || cameFromPin) && !besideGroups && onlyPinsBeside && !hidesPins
            && tabs.contains { $0.id != tab.id && $0.pin != nil && !$0.asleep }
        let onlyPins = (prefs.newTabAfterLast || hidesPins) && !backToPin && onlyPinsBeside
        let onlyKept = besideGroups && !kept(tab) && !tabs.contains { $0.id != tab.id && !kept($0) }
        if activeID == tab.id, onlyPins || onlyKept {
            if tab.isBlank {
                if besideGroups {
                    keepEmpty(tab)
                } else {
                    closeEmptyWindow(tab)
                }
                return
            }
            if hidesPins, !besideGroups, closesWindow(withPage: tab) {
                window?.performClose(nil)
                return
            }
            let fresh = Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
            fresh.leftByLastClose = prefs.floatingNewTab
            prepare(fresh)
            remember(tab, at: index, partner: partner?.id, onLeft: pair?.isBefore(tab.id, partner?.id) ?? false)
            tab.close()
            tabs[index] = fresh
            activeID = fresh.id
            typed = ""
            removeEmptyGroup(tab.groupID)
            rememberSession()
            return
        }

        // The new tab left by putting the last pin down (see leave), closed
        // with nothing beside it but pins already put down: landing on one
        // woke the pin just put down, and ⌘W went pin, new tab, pin, new tab
        // for ever (#1480). It closes the window, as the only tab does.
        // A pin still open is gone back to, as before: ⌘T then ⌘W over it.
        if activeID == tab.id, tab.isBlank, !besideGroups,
           !tabs.contains(where: { $0.id != tab.id && ($0.pin == nil || !$0.asleep) }) {
            closeEmptyWindow(tab)
            return
        }

        remember(tab, at: index, partner: partner?.id, onLeft: pair?.isBefore(tab.id, partner?.id) ?? false)
        tab.close()
        tabs.remove(at: index)
        removeEmptyGroup(tab.groupID)
        if activeID == tab.id {
            // The neighbour on the right, or the last one if there is no
            // right — through select(), same as everywhere else you land on
            // a tab, so one that was never built yet actually wakes up
            // instead of sitting there blank until a manual reload. Asked
            // for, the tab viewed before this one comes first, as ⌃Tab
            // would take you there. Search's own pages go back whatever the
            // switch says: History or Settings is called up over what you
            // were doing, as their cards were before 1.0.7. Closing one
            // shouldn't leave you on its neighbour, or on the last tab when
            // ⌘Y brought forward a History tab kept at the end of the row.
            // A page a link just opened in front goes back to the page it
            // came from too, while that is still the tab you were on before
            // it: it was opened at the end of the row, and its neighbour
            // there is a tab you weren't reading.
            let back = tabBefore(tab, awake: true)
            let before = goingBack || prefs.closeGoesBack || tab.page != nil ? back
                : back.flatMap { $0.id == tab.opener ? $0 : nil }
            // The empty tab closed beside a pin still open: that pin, the one
            // viewed last if it is one, never a pin put down (see backToPin).
            let openPin = backToPin
                ? (back.flatMap { $0.pin != nil && !$0.asleep ? $0 : nil } ?? tabs.first { $0.pin != nil && !$0.asleep })
                : nil
            let neighbour = tabs[min(index, tabs.count - 1)]
            select(partner ?? openPin ?? before
                   ?? (hides(neighbour) ? tabs.last { !hides($0) && standsInRow($0) } : nil) ?? neighbour)
        }
        rememberSession()
    }

    /// Whether closing `tab`, a page, closes its window: it is the window's
    /// only tab, no pin or group beside it, and Settings › Tabs › Close the
    /// window with its last page is on (#1839). Pins the window leaves out
    /// don't count (see Pinless.swift).
    func closesWindow(withPage tab: Tab) -> Bool {
        prefs.closesWindowWithLastPage && !prefs.keepWindowAfterLast && !isPopup
            && tabs.contains { $0 === tab } && tabs.allSatisfy { $0 === tab || hides($0) } && !tab.isBlank
    }

    /// The empty tab left where closing it would close the window: its
    /// field emptied and given the keyboard, as a new tab's.
    private func keepEmpty(_ tab: Tab) {
        typed = ""
        tab.draft = ""
        editing = false
        focusRequest += 1
    }

    /// Closing the window's last tab, an empty one, closes the window, unless
    /// Settings › Tabs › Keep the window when its last tab closes is on: then
    /// the tab stays, as in Arc, and ⇧⌘W is how the window goes (idea 1102).
    private func closeEmptyWindow(_ tab: Tab) {
        if keepsEmptyTab { keepEmpty(tab) } else { NSApp.keyWindow?.performClose(nil) }
    }

    /// The window's last tab, an empty one, stays when closed: with Keep the
    /// window when its last tab closes, and in a space of a window that
    /// shows others, where ⌘W on a space's empty tab closed the window and
    /// every other space with it (#2470). ⇧⌘W still closes the window.
    /// Not with Close the window with its last page: the only page closes
    /// the window there, other spaces or not, and the new tab left beside
    /// pins stayed whatever ⌘W was pressed (reported by email).
    var keepsEmptyTab: Bool {
        prefs.keepWindowAfterLast || (showsSpaces && spaces.count > 1 && !prefs.closesWindowWithLastPage)
    }

    /// Everything but this one. Pinned tabs are put down rather than removed —
    /// they are not open pages so much as places kept.
    func closeOthers(but keep: Tab) {
        select(keep)
        // The list is read once: closing walks the row and can add to it.
        let kept = split(for: keep)?.tabs ?? [keep.id]
        closeTogether(tabs.filter { !kept.contains($0.id) })
        select(keep)
    }

    /// Everything but the tabs picked in the column, and the pages paired
    /// with them, as Close Other Tabs leaves one.
    func closeOthers(but keep: [Tab]) {
        guard let first = keep.first else { return }
        let kept = Set(keep.flatMap { split(for: $0)?.tabs ?? [$0.id] })
        let front = keep.first { $0.id == activeID } ?? first
        select(front)
        closeTogether(tabs.filter { !kept.contains($0.id) })
        select(front)
    }

    /// Closes `going` as one step for ⇧⌘T, as Clear and Close Tabs Below are.
    private func closeTogether(_ going: [Tab]) {
        guard !going.isEmpty else { return }
        closingTogether(.tabs) { _ in closeGoing(going) }
    }

    /// The tabs of one bulk close, from the bottom. Read before closing:
    /// closing can add to the row, as the last tab beside pins leaves an
    /// empty one.
    private func closeGoing(_ going: [Tab]) {
        for tab in going.reversed() { close(tab) }
    }

    /// The row already follows the groups' order, including folded members.
    /// Both pages of the clicked split stay; pins keep their places too.
    func tabsBelow(_ tab: Tab) -> [Tab] {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return [] }
        let members = split(for: tab)?.tabs ?? []
        let end = members.compactMap { id in tabs.firstIndex { $0.id == id } }.max().map { max(index, $0) } ?? index
        return tabs.dropFirst(end + 1).filter { $0.pin == nil }
    }

    /// The loose tabs above this one (to its left with tabs across the top),
    /// as tabsBelow's are below: pins stay, and so do both pages of the
    /// clicked split.
    func tabsAbove(_ tab: Tab) -> [Tab] {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return [] }
        let members = split(for: tab)?.tabs ?? []
        let start = members.compactMap { id in tabs.firstIndex { $0.id == id } }.min().map { min(index, $0) } ?? index
        return tabs.prefix(start).filter { $0.pin == nil }
    }

    /// Close Tabs Above (Close Tabs to the Left across the top), as Close
    /// Tabs Below: one step for ⇧⌘T.
    func closeTabsAbove(_ tab: Tab) {
        let going = tabsAbove(tab)
        guard !going.isEmpty else { return }
        closingTogether(.tabs) { _ in
            if going.contains(where: { $0.id == activeID }) { select(tab) }
            closeGoing(going)
        }
    }

    func closeTabsBelow(_ tab: Tab) {
        let going = tabsBelow(tab)
        guard !going.isEmpty else { return }
        closingTogether(.tabs) { _ in
            // Move off a page being closed before walking the row, so its
            // neighbours do not wake only to be closed in turn.
            if going.contains(where: { $0.id == activeID }) { select(tab) }
            // Undo inserts in reverse closing order. Closing from the bottom
            // brings them back in order even if tabs above have since gone.
            closeGoing(going)
        }
    }

    /// ⌘W, or the tab menu's Close Tabs, with tabs picked in the column (⌘-
    /// or ⇧-click): each one handled as ⌘W handles it, and everything closed
    /// is remembered as one, so one ⇧⌘T brings it back. The pages on screen
    /// go last: closed first, a neighbour would wake only to be closed.
    func closePickedTabs() {
        let going = pickedTabs, onScreen = visibleTabIDs
        guard !going.isEmpty else { return }
        clearTabSelection()
        closingTogether(.tabs) { _ in
            for tab in going where !onScreen.contains(tab.id) { closeTab(tab) }
            for tab in going where onScreen.contains(tab.id) { closeTab(tab) }
        }
    }

    /// Arc's Clear, on the line above the tabs that come and go: each of
    /// them closed as ⌘W closes it, and all of it remembered as one, so a
    /// single ⇧⌘T puts every tab back. Pins stay, and so does a tab group:
    /// a section you named is one you are keeping. The page on screen goes
    /// last, once an empty tab has taken its place: closed first, a
    /// neighbour would wake only to be closed. With Clear keeps the tab
    /// you're on (off unless turned on), a first click leaves the pages on
    /// screen and the tabs picked in the column. A second click clears the
    /// remaining loose tabs (#1976, #2223).
    func clearTabs() {
        let loose = tabs.filter { $0.pin == nil && !$0.bench && group(of: $0) == nil }
        guard !loose.isEmpty else { return }
        let keeping = visibleTabIDs.union(pickedTabs.map(\.id))
        let others = loose.filter { !keeping.contains($0.id) }
        let going = prefs.clearKeepsFront && !others.isEmpty ? others : loose
        closingTogether { batch in clear(going, batch: batch) }
    }

    /// The window brought back by the Dock icon, ⌘N or a link after the
    /// last one was closed, with Settings › General › When Search opens on
    /// a New Tab page: fresh, as a launch leaves it. Pins, groups and named
    /// tabs stay; the others go together, so one ⇧⌘T brings them back,
    /// and a New Tab is in front (#2130).
    func startFreshAgain() {
        let going = tabs.filter { $0.pin == nil && $0.name == nil && !$0.bench && group(of: $0) == nil }
        if !going.isEmpty { closingTogether { batch in clear(going, batch: batch) } }
        if active?.isBlank != true { newTab() }
    }

    /// Tabs closed as one act: remembered together, so
    /// that one ⇧⌘T brings every one of them back (see reopen(batch:)), and
    /// the one you were on, if it went too, in front.
    func closingTogether(_ kind: CloseKind = .clear, _ close: (UUID) -> Void) {
        let batch = UUID(), was = activeID
        closedTabs.batching = (batch, kind)
        defer {
            closedTabs.batching = nil
            if let at = ghosts.lastIndex(where: { $0.batch == batch && $0.was == was }) { ghosts[at].front = true }
        }
        close(batch)
    }

    private func clear(_ going: [Tab], batch: UUID) {
        closedTabs.lastClear = (batch, nil)
        for tab in going where !visibleTabIDs.contains(tab.id) { close(tab) }
        let onScreen = going.filter { visibleTabIDs.contains($0.id) }
        // Already an empty tab in front: that is where Clear leaves you.
        guard !onScreen.isEmpty, !(onScreen.count == 1 && onScreen[0].isBlank) else { return }
        // After the others went, so it can't reuse an empty one among them.
        // It may still reuse one of yours, in a group: that one is yours to
        // keep, and only a tab Clear made is taken away again by the undo.
        let had = Set(tabs.map(\.id))
        if active?.shy == true { addBlankPrivateTab() } else { newTab() }
        closedTabs.lastClear = (batch, activeID.flatMap { had.contains($0) ? nil : $0 })
        for tab in onScreen where tab.id != activeID { close(tab) }
    }
}
