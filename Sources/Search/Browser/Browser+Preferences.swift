import WebKit
import Combine

/// Script choices that can change during a synchronous delivery from
/// @Published. The value being delivered already belongs to the next
/// document even though the preference still returns its previous value.
struct DocumentOptions {
    var contacts: Bool
    var cards: Bool
    var autoScroll: Bool
    var videoKeys: Bool
    var showsLinks: Bool
    var passkeys: Bool

    @MainActor
    init(_ preferences: Preferences) {
        contacts = preferences.fillsContacts
        cards = preferences.fillsCards
        autoScroll = preferences.autoScroll
        videoKeys = preferences.videoKeys
        showsLinks = preferences.showsLinks
        passkeys = preferences.passkeys
    }
}

extension Browser {
    /// Keep each tab's hidden elements intact. A sleeping tab has no
    /// document to update and will read its own settings when it wakes.
    private func rearm(_ option: WritableKeyPath<DocumentOptions, Bool>, to value: Bool,
                       parked: Bool = true, current: (WKWebView) -> Void = { _ in }) {
        var options = DocumentOptions(prefs)
        options[keyPath: option] = value
        for tab in parked ? tabs + parkedTabs : tabs {
            tab.arm(hiding: curtain.css(on: curtain.host(of: tab.address)), using: options)
            if let web = tab.built { current(web) }
        }
    }

    /// The few settings that something else has to be told about. The rest are
    /// read where they are used.
    func follow() {
        followStore()
        // Spaces turned off: back to the first, whose tabs are the ones there
        // were before (see Spaces.swift).
        prefs.$usesSpaces
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                if websitePopup {
                    if !on, spaceID != homeSpaceID { window?.close() }
                    return
                }
                guard !privateWindow else { return }
                guard !isPopup else { return }
                if on { preloadSpaces() } else { leaveSpaces() }
            }
            .store(in: &bag)
        // Swipe back closes a tab a link opened, switched: the tabs already
        // open follow it, not only those opened from now on.
        prefs.$swipeBackCloses
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.armSwipeCloseEverywhere() }
            .store(in: &bag)
        // Same tabs in every window, switched: on, every window's open tabs
        // come together, nothing lost; off, each window keeps what it has.
        // Received on the next turn, once the setting has changed.
        prefs.$mirrorsTabs
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] on in
                guard let self, !isPopup, !retired else { return }
                if on { joinTwins() } else { leaveTwins() }
            }
            .store(in: &bag)
        // Pins in every space, or Spaces, switched: every row takes the
        // shared pins or lets them go. Received on the next turn of the run
        // loop, once the setting has changed, so the rows are built from
        // what it is now.
        prefs.$sharesPins.dropFirst().map { _ in () }
            .merge(with: prefs.$usesSpaces.dropFirst().map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.sharedPinsChanged()
                // Whoever held the shared pages before the switch may hold
                // none now (see claimSharedPins).
                self?.claimSharedPins()
            }
            .store(in: &bag)
        prefs.$pinsSameTab.dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sharedPinReuseChanged() }
            .store(in: &bag)
        // Peek stays with its tab turned off: a peek hidden behind another
        // tab goes at once, as that tab would have put it away, and so do
        // the ones waiting on other tabs. Left, they would come back over
        // whatever tab is in front.
        prefs.$peekStays
            .dropFirst()
            .sink { [weak self] on in
                guard let self, !on else { return }
                if let from = peekFrom, !visibleTabIDs.contains(from) { closePeek() }
                closeParkedPeeks()
            }
            .store(in: &bag)
        // What is on screen, read once the setting has changed: a peek
        // hidden or shown by it plays or waits (see followPeek).
        prefs.$peekStays.dropFirst().map { _ in () }
            .merge(with: prefs.$splitView.dropFirst().map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.followPeek() }
            .store(in: &bag)
        prefs.$usesTabGroups
            .dropFirst()
            .sink { [weak self] on in
                guard let self, on else { return }
                // Sent before the setting changes, so it is passed on.
                arrangeGroupedTabs(on)
                writeSession(now: true)
            }
            .store(in: &bag)
        prefs.$splitView
            .dropFirst()
            .sink { [weak self] on in
                // Off, the pairs stay, as groups do; back on, the ones that
                // came apart meanwhile go. The others' files are looked at
                // when their spaces come back (see restoreRow).
                guard let self else { return }
                // Off, no page is drawn over on its own: what a page asked
                // is answered as dismissed rather than left unanswered.
                guard on else { return dropQuestions() }
                splits = splits.filter { Browser.holds($0, in: self.tabs) }
                for key in parked.keys {
                    if let row = parked[key] { parked[key]?.splits = row.splits.filter { Browser.holds($0, in: row.tabs) } }
                }
                writeSession(now: true)
            }
            .store(in: &bag)
        prefs.$shielded
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                pageServices.loading.shield.enabled = on
                pageServices.loading.shield.apply()
                announce(on ? "Ads and trackers blocked" : "Blocking off — reload to see the difference")
            }
            .store(in: &bag)

        // The look changes — from Settings, or from the Mac while set to
        // System — and the icons a site keeps for each scheme change with it.
        // A beat after, so the appearance has actually turned over.
        prefs.$look
            .dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.relook() }
            }
            .store(in: &bag)
        DistributedNotificationCenter.default().publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard self?.prefs.look == .system else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.relook() }
            }
            .store(in: &bag)

        prefs.$bench
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                if on {
                    automation.bench.start(for: self)
                    announce(automation.bench.running ? "Scripts can drive Search — see ./bench" : "The bench couldn't open")
                } else {
                    automation.bench.stop()
                    announce("The bench is closed")
                }
            }
            .store(in: &bag)

        prefs.$agents
            .dropFirst()
            .removeDuplicates()
            .sink { [automation] on in
                if on { automation.agents.start() } else { automation.agents.stop() }
            }
            .store(in: &bag)

        // Every tab's next page, and the page each is showing now: the form
        // script looks at boxes for your card only with this on.
        prefs.$fillsContacts
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] on in
                guard let self else { return }
                rearm(\.contacts, to: on) { web in
                    web.evaluateInSearch(FormRelay.contacts(on || self.prefs.fillsCards))
                }
            }
            .store(in: &bag)
        // Cards and addresses saved in Search: every tab's next page, and
        // the flags of the pages up now (a page loaded before it was on
        // finds card boxes once reloaded).
        prefs.$fillsCards
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] on in
                guard let self else { return }
                rearm(\.cards, to: on) { web in
                    web.evaluateInSearch(FormRelay.contacts(on || self.prefs.fillsContacts) + CardRelay.cards(on))
                }
                if !on { cardOffering = nil }
            }
            .store(in: &bag)

        // Every tab's next page, and the page each is showing now (see AutoScroll.swift).
        prefs.$autoScroll
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                rearm(\.autoScroll, to: on) { web in
                    web.evaluateInSearch(on ? AutoScroll.script : AutoScroll.off)
                }
            }
            .store(in: &bag)

        // Google Meet's own little window: its scripts from the next page
        // on, after the new value has been stored;
        // off, the windows open now close.
        prefs.$meetPiP
            .dropFirst()
            .sink { [weak self] on in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !on { self.pageServices.meetPanels.all.forEach { $0.close() } }
                    for tab in self.tabs + self.parkedTabs {
                        tab.arm(hiding: self.curtain.css(on: self.curtain.host(of: tab.address)))
                    }
                }
            }
            .store(in: &bag)

        // The same for the keys on a video's controls (see VideoKeys.swift).
        prefs.$videoKeys
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                rearm(\.videoKeys, to: on) { web in
                    web.evaluateInSearch(on ? VideoKeys.script : VideoKeys.off)
                }
            }
            .store(in: &bag)

        // And for a video scrolled past (see ScrolledPast.swift), once the
        // setting is written, which `arm` reads.
        prefs.$floatsScrolled
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                guard let self else { return }
                if !on { playback.scrolledOut = false }
                for tab in tabs + parkedTabs {
                    tab.arm(hiding: curtain.css(on: curtain.host(of: tab.address)))
                    tab.built?.evaluateInSearch(on ? ScrolledPast.watch : ScrolledPast.off)
                }
            }
            .store(in: &bag)

        // A site's own style (see SiteStyles.swift), written or switched off.
        pageServices.display.styles.changed
            .sink { [weak self] host in self?.restyle(host) }
            .store(in: &bag)

        // Your own page scripts (UserScripts.swift): toggled or reloaded.
        pageServices.display.scripts.changed
            .sink { [weak self] in
                guard let self else { return }
                for tab in tabs + parkedTabs {
                    tab.arm(hiding: curtain.css(on: curtain.host(of: tab.address)))
                }
            }
            .store(in: &bag)

        // Dark pages (see Dusk.swift), turned on or off, paused, or switched
        // for a site: every tab's next page, and the page each is showing now.
        pageServices.display.appearance.$revision
            .dropFirst()
            .sink { [weak self] _ in
                // Published before it is set; the pages read the set one.
                DispatchQueue.main.async { self?.redusk() }
            }
            .store(in: &bag)
        // A page darkened or let go: the View menu's line says which.
        pageServices.display.appearance.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &bag)

        // Every tab's next page, and the page each is showing now.
        prefs.$showsLinks
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                if !on { linkStatus.dismiss() }
                rearm(\.showsLinks, to: on) { web in
                    web.evaluateJavaScript(on ? HoveredLink.script : HoveredLink.off, in: nil, in: .defaultClient)
                }
            }
            .store(in: &bag)

        // Every open page that hasn't a size of its own takes the new one.
        // Asleep, a tab has no page to resize; it takes it on waking.
        prefs.$pageZoom
            .dropFirst()
            .sink { [weak self] _ in
                // Published before it is stored; the tabs read the stored one.
                DispatchQueue.main.async {
                    guard let self else { return }
                    for tab in self.tabs + self.parkedTabs where tab.built != nil { tab.applyRememberedZoom() }
                }
            }
            .store(in: &bag)

        prefs.$passkeys
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                // @Published delivers before the property changes. Pass
                // this value to the scripts installed during that delivery.
                // Each tab keeps whatever is hidden on the site it is showing:
                // re-arming with nothing would quietly restore every element
                // this person had taken off, everywhere.
                rearm(\.passkeys, to: on, parked: false)
                announce(on ? "Passkeys offered again — reload the page" : "Sites will ask for a password instead")
            }
            .store(in: &bag)

        // The window and the menus are drawn from this object; a setting that
        // changes what they show has to be heard here.
        prefs.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &bag)

        // Settings › Auto-play: every tab's next page view follows.
        prefs.$waitsForPlay.dropFirst().map { _ in () }
            .merge(with: prefs.$playsSound.dropFirst().map { _ in () })
            .sink { [weak self] _ in
                guard let self else { return }
                DispatchQueue.main.async { for tab in self.tabs + self.parkedTabs { tab.playbackChanged() } }
            }
            .store(in: &bag)

        // Autocorrect reaches WebKit from the WebKit text adapter, for
        // every page at once; each window only says so.
        prefs.$autocorrect
            .dropFirst()
            .sink { [weak self] on in
                self?.announce(on ? "Autocorrect on" : "Autocorrect off")
            }
            .store(in: &bag)
    }

    /// Edit › Substitutions: whether one is on in pages. WebKit keeps a
    /// single answer for every page, so the tab in front's view speaks for
    /// all of them.
    func substitutes(_ kind: Substitution) -> Bool {
        prefs.substitutions.isOn(kind, in: active?.built)
    }

    /// Edit › Substitutions: one switched for every page. Sent to the page's
    /// view rather than to whatever has the keyboard, so the address field
    /// having the caret doesn't make it switch only that field.
    func toggleSubstitution(_ kind: Substitution, in web: WKWebView? = nil) {
        prefs.substitutions.toggle(kind, in: web ?? active?.built ?? (tabs + parkedTabs).lazy.compactMap(\.built).first)
        objectWillChange.send()
    }

    private func relook() {
        pageServices.display.icons.relook(tabs.filter { !$0.asleep })
        // Dark pages are only ever put into a page while Search is dark: a
        // change of look takes them in, or lets them go.
        redusk()
    }

    /// The user asked to turn on contact suggestions in this window.
    /// Neither denial nor a missing personal card may enable the switch.
    func requestContactFilling() async {
        guard await contactOffers.ask() else {
            announce("Search may not read Contacts: System Settings › Privacy & Security › Contacts")
            return
        }
        guard await contactOffers.reload() else {
            announce("No card of yours in Contacts: pick yours there, then Card › Make This My Card")
            return
        }
        prefs.fillsContacts = true
    }
}
