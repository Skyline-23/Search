import Combine
import WebKit

extension Browser {
    func startWindow(record: WindowRecord?, shown: UUID) {
        // Asked to stay out of the way: it starts that way (see Fold.swift).
        folded = prefs.sidebar && prefs.sideHides
        // Otherwise as it was left: folded with ⌘S when the window was last
        // open, it is folded again (idea 738). The first window's line is
        // the first in windows.json; another's, or a new one's, is its record.
        if !folded, !websitePopup {
            folded = (record ?? Browsers.read().first)?.folded == true
        }
        // Pins left out as they were, the same way (see Pinless.swift).
        // Set before its rows are read, so a pin in front there is left
        // for a tab the window shows (see the end of init).
        if !websitePopup, !privateWindow {
            pinless = (record ?? Browsers.read().first)?.pinless == true
        }

        observeWindow()

        // Yesterday's tabs, or one empty one. Either way a web view is built
        // now, which starts a content process while the window is still being
        // drawn — so the first address you type navigates instead of waiting
        // for WebKit to get up.
        defer {
            follow()
            if !isPopup { watchForSleep() }
            // Before the first frame: tabs whose time ran out while Search
            // was quit are gone, rather than drawn and taken away a minute on.
            if !isPopup { closeLeftAlone() }
            // A pin in front of a window that leaves them out: a tab it
            // shows instead, once the window is made (see Pinless.swift).
            if hidesPins { DispatchQueue.main.async { [weak self] in self?.leaveHiddenPin() } }
        }

        if let record {
            // Another window: the space it showed, and its own rows.
            self.record = record
            if prefs.usesSpaces || websitePopup, spaces.contains(where: { $0.id == record.space }) { spaceID = record.space }
            // The first window of its profile this run: its rows, if it
            // brought any (⇧⌘T, last launch's windows.json), are the
            // profile's session files from now on; a new one reads them.
            if usesFiles {
                for (key, row) in record.rows {
                    guard let space = UUID(uuidString: key), spaces.contains(where: { $0.id == space }) else { continue }
                    Session.write(now: true, space: space, row)
                }
                self.record.rows = [:]
            }
        } else if prefs.usesSpaces, spaces.contains(where: { $0.id == shown }) {
            // The space you were in, when there are spaces (see Spaces.swift).
            spaceID = shown
        }
        if record == nil { Spaces.current = spaceID }
        // A website pop-up holds only the page WebKit hands over: no pins,
        // restored tabs or warm pages from other spaces.
        guard !websitePopup, !privateWindow else { return }
        if prefs.reusesSharedPins {
            // The window's line is read only here, where the space on screen
            // can't say who holds the shared pages: one with its own sign-ins.
            if sharesPinPages(in: spaceID) {
                spaceMotion.sharedPinOwner = spaceID
            } else if let owner = (record ?? Browsers.read().first)?.sharedPinOwner,
                      spaces.contains(where: { $0.id == owner }), sharesPinPages(in: owner) {
                spaceMotion.sharedPinOwner = owner
            }
        }
        restoreSession()
        // The open tabs every window lists, a turn from now: by then a
        // window made for an extension's pop-up is known to be one, and has
        // none of them (see joinTwins).
        if prefs.mirrorsTabs { DispatchQueue.main.async { [weak self] in self?.joinTwins() } }
        // After the first frame, a space a turn: the other spaces' rows are
        // only for a swipe to show beside this one, and made here, every tab
        // of every space was made before the window could draw (see
        // preloadSpaces).
        if prefs.usesSpaces { Links.onceShown { [weak self] in self?.preloadSpaces(gradually: true) } }
    }

    private func observeWindow() {
        // The History menu lists the last few places: a change to those is
        // passed on to the menu, from the history of whichever space is on
        // screen (see recentMenu).
        $spaceID
            .removeDuplicates()
            .map { [profileStores] in profileStores.history($0).recentChanges }
            .switchToLatest()
            .sink { [weak self] in self?.recentMenu.objectWillChange.send() }
            .store(in: &bag)

        prefs.$offersMessageCodes.removeDuplicates().dropFirst()
            .filter { !$0 }
            .sink { [weak self] _ in
                self?.tabs.forEach { $0.built?.clearMessageCodeHint() }
            }
            .store(in: &bag)

        // A page's passkeys for under its field, arriving while the caret
        // is already there, or going with the page's request.
        NotificationCenter.default.publisher(for: Passkeys.offeredChanged)
            .sink { [weak self] note in
                guard let self, let web = note.object as? WKWebView, let field = credentials.field, let tab = tab(for: web),
                      tab.id == field.tab
                else { return }
                credentials.looked = nil
                hang(from: tab, field.spot, passwords: field.passwords, name: field.name, code: field.code)
            }
            .store(in: &bag)

        // So are the pins.
        NotificationCenter.default.publisher(for: Pins.changed)
            .sink { [weak self] note in
                guard let self, !isPopup, (note.object as? Browser) !== self else { return }
                if note.userInfo?["shared"] as? Bool == true {
                    // Another profile's are nothing to this window.
                    guard (note.userInfo?["profile"] as? UUID) == profileID else { return }
                    return sharedPinsChanged()
                }
                guard let space = note.userInfo?["space"] as? UUID else { return }
                pinsChanged(in: space)
            }
            .store(in: &bag)

        // And, with Same tabs in every window, the open tabs (Twins.swift).
        NotificationCenter.default.publisher(for: Twins.changed)
            .sink { [weak self] note in
                guard let self, (note.object as? Browser) !== self,
                      let space = note.userInfo?["space"] as? UUID else { return }
                twinsChanged(in: space)
            }
            .store(in: &bag)

        // The spaces are every window's: one renamed, added or taken away in
        // another window is so here too.
        NotificationCenter.default.publisher(for: Spaces.changed)
            .sink { [weak self] note in
                guard let self, let all = note.object as? [Space] else { return }
                if websitePopup {
                    if !all.contains(where: { $0.id == self.spaceID }) { window?.close() }
                    return
                }
                guard !isPopup else { return }
                // This profile's alone, in the order the user arranged them.
                let list = profileStores.spaces()
                guard list != spaces, !list.isEmpty, all.contains(where: { $0.id == list[0].id }) else { return }
                spaces = list
                // The private window's home gone: the profile's next one,
                // its private tabs where they are.
                if !list.contains(where: { $0.id == self.spaceID }) {
                    if privateWindow { spaceID = homeSpaceID } else { enter(list[0].id) }
                }
            }
            .store(in: &bag)
    }
}
