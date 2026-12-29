import Foundation

extension Browser {
    /// ⌃Tab: the space's tabs, the most recently used first, and the small
    /// windows beside them. Nothing changes until ⌃ is let go of
    /// (`commitTabSwitch`).
    func switchTabs(backwards: Bool) {
        guard let activeID else { return }
        tabSwitcher.partners = switcherPartners
        tabSwitcher.step(row: switcherRow, current: activeSplit?.left ?? activeID,
                         backwards: backwards, moons: windows.littleWindows.stacked, behindFirst: prefs.switcherBehindFirst)
    }

    /// Previous or Next Visited Tab: one step along the trail of tabs you
    /// were on (TabJumps), at once, with no switcher. Only this space's
    /// tabs; a pin put down wakes, as a click on it would.
    func jumpTab(back: Bool) {
        let row = Dictionary(tabs.filter { standsInRow($0) && !hides($0) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let id = tabJumps.step(back: back, usable: { row[$0] != nil }), let tab = row[id] else { return }
        select(entry(tab), taking: true)
    }

    /// The row's tabs the switcher offers: not a pin put down, nor a grouped
    /// tab put away, which hold no page and are drawn dimmed in the column as
    /// closed (#1092). With `tabs.switcherLeavesOutPins` on, pinned tabs are
    /// left out (#1110). The tab you're on stays, whatever it is.
    private var switcherRow: [Tab.ID] {
        let current = activeSplit?.left ?? activeID
        let leavesOutPins = prefs.switcherLeavesOutPins || hidesPins
        return tabs.filter { tab in
            standsInRow(tab) && (!leavesOutPins || tab.pin == nil || tab.id == current)
                && (tab.id == current || !tab.asleep
                    || (tab.pin == nil && !(prefs.usesTabGroups && group(of: tab) != nil)))
        }.map(\.id)
    }

    /// A pair once, under its first page, pictured with its other one.
    var switcherPartners: [Tab.ID: Tab.ID] {
        prefs.splitView ? Dictionary(splits.map { ($0.left, $0.right) }, uniquingKeysWith: { first, _ in first }) : [:]
    }

    /// The row as the switcher's grid shows it, for a small window's
    /// switcher to show as its planet (see TabSwitcher.ordered).
    var switcherPlanet: [Tab.ID] {
        tabSwitcher.ordered(row: switcherRow, current: activeSplit?.left ?? activeID,
                            behindFirst: prefs.switcherBehindFirst)
    }

    /// A letter pressed on a card while a switcher is up (see
    /// TabSwitcher.Action): the card's tab, or its small window, as its ⌘
    /// key would have it. `switcher` is the one the card is in, this
    /// window's or a small window's.
    func act(_ action: TabSwitcher.Action, onCard id: Tab.ID, in switcher: TabSwitcher) {
        if let little = windows.littleWindows.holding(id) { return little.act(action, in: switcher) }
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        // A pair is one card: what's done to it is done to both its pages.
        let partner = switcher.partners[id].flatMap { other in tabs.first { $0.id == other } }
        switch action {
        case .close:
            // A pin not on screen is put down where it is and keeps its
            // card, as ⌘W puts one down, without taking you anywhere; a tab
            // in a group can be put away the same way (closeTab).
            if tab.pin != nil || putsAway(tab), id != activeID, partner == nil {
                tab.rest()
                writeSession(now: true)
                return switcher.redraw()
            }
            switcher.remove(id)
            close(tab)
            if let partner { close(partner) }
        case .reload:
            tab.reload()
            partner?.reload()
        case .mute:
            tab.toggleMute()
            partner?.toggleMute()
            switcher.redraw()
        case .keep:
            break
        }
    }

    /// A tab picked in a small window's switcher: that tab, in this window,
    /// in front. A test run goes to the tab and puts nothing on a screen.
    func bringForward(_ id: Tab.ID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        select(entry(tab), taking: true)
        guard !Store.testing, let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// A click while the switcher is up, at a point in the window's own
    /// top-left coordinates: on a card, that card; outside the panel, the
    /// switcher goes. True when the click was the switcher's. Taken before any
    /// view sees it, because ⌃ is held for as long as the switcher is up, and
    /// a ⌃-click is a right-click to AppKit, not a click the card's button
    /// can be counted on to take. From #358, by oddharsh.
    func clickTabSwitcher(at point: CGPoint) -> Bool {
        tabSwitcher.click(at: point, pick: { commitTabSwitch(picking: $0) },
                          close: { [self] in act(.close, onCard: $0, in: tabSwitcher) })
    }

    func commitTabSwitch(picking id: Tab.ID? = nil) {
        guard let target = tabSwitcher.finish(picking: id) else { return }
        if let tab = tabs.first(where: { $0.id == target }) {
            select(entry(tab), taking: true)
        } else {
            // A moon: its small window comes forward, and the row stays as
            // it was. Open in Search is still what moves it in.
            windows.littleWindows.holding(target)?.front()
        }
    }

    /// A popup has one page; links that need tabs return to its Space.
    var tabDestination: Browser {
        guard websitePopup else { return self }
        // A private page's pop-up, with private tabs in a window of their own:
        // its tabs go there, never in among your regular ones.
        if active?.shy == true, prefs.privateTabsInSeparateWindow {
            return windows.privateWindow(profile: profileID) { $0 }
        }
        let destination = windows.ensureWindow()
        destination.switchSpace(to: spaceID)
        return destination
    }
}
