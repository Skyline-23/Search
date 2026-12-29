import Combine
import AppKit
import WebKit

extension Browser {
    /// The row of tabs the space on screen had last time, or one empty tab.
    /// The pins are every window's (see Pins.swift): a window new to this
    /// space has them too, before an empty tab.
    func restoreSession() {
        windows.performance.mark("restoreStart")
        defer { windows.performance.mark("restored") }
        let saved = twinned(readRow(spaceID), space: spaceID)
        tabGroups = (saved.groups ?? []).filter { group in
            saved.tabs.contains { $0.groupID == group.id }
        }
        let restored = restoreRow(saved, space: spaceID, groups: tabGroups)
        splits = restored.splits
        tabs += restored.tabs
        twinsSoon()
        // No tab in front (a fresh start, see Session.startFresh): an empty
        // one beside the pins.
        let front = saved.tabs.isEmpty || saved.active < 0 ? nil
            : restored.active.flatMap { id in tabs.first { $0.id == id } } ?? tabs.first { $0.pin == nil } ?? tabs.first
        guard let first = front else {
            frontBlank()
            return
        }
        activeID = first.id
        // Its page loads at once: WebKit's network process is started now,
        // as early as it always was, rather than with the page (WebsiteNetwork).
        if first.isWeb { pageServices.connections.prepareNetwork() }
        // Only the panes in view load. Started hidden, they wait for the
        // extensions' early scripts (#199). On either launch, wake() waits
        // for any extension that lists the page for messages (#1769).
        if #available(macOS 15.4, *), NSApp.isHidden, extensionOwner.starting {
            extensionOwner.started(within: 1.5)
                .sink { [weak self] in self?.wakeShown() }
                .store(in: &bag)
        } else {
            wakeShown()
        }
    }

    /// An empty tab at the end of the row, in front: a row with nothing in
    /// front (a fresh start, see Session.startFresh) opens on one, beside its
    /// pins, rather than on the first of them.
    func frontBlank() {
        // A blank tab costs nothing until it is asked for its page: its web
        // view is made at the first key typed into its field (warmBlank),
        // not a moment after launch. Made then, it started WebKit's GPU
        // process at once, 4.5 MB and a process more for a browser at rest
        // that may never be given an address.
        let tab = spaceMotion.blanksAhead.removeValue(forKey: spaceID) ?? Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
        adopt(tab)
        activeID = tab.id
    }

    /// The blank tab in front, its page made as soon as something is typed
    /// for it, so that the address finds WebKit's helpers started by the
    /// time Return is pressed, as it did when the page was made a second
    /// after launch. Once: a tab's page is never made twice.
    func warmBlank() {
        guard !typed.isEmpty, let tab = active, tab.isBlank, tab.built == nil else { return }
        _ = tab.web
    }

    func writeSession(now: Bool = false) {
        guard regularWindow, !retired else { return }
        // The pins as they are here, for the other windows (see Pins.swift):
        // the space's own, and the ones every space shows (only from a row
        // that holds them: see Pins.sharedToWrite).
        if prefs.showsSharedPins { keepBlocks() }
        let defs = pinDefs(tabs)
        let everywhere = Set(tabs.filter(\.everywhere).compactMap(\.pinID))
        let parts = Pins.split(defs, shared: everywhere)
        let folders = prefs.pinFolders ? windows.pins.folders(spaceID) : []
        windows.pins.set(spaceID, PinTree.kept(parts.own, folders: folders), from: self)
        if let shared = Pins.sharedToWrite(parts.shared, showing: prefs.showsSharedPins),
           windows.pins.setShared(shared, from: self) {
            for space in Array(parked.keys) { pinsChanged(in: space) }
        }
        writeRow(spaceID, session(tabs, active: activeID, groups: tabGroups, splits: splits,
                                  aside: lifted(from: spaceID, besides: tabs)), now: now)
        twinsSoon()
    }

    /// Tabs lifted from a space into small windows, not back in its row.
    /// A quit would otherwise forget them: they come back in the row.
    func lifted(from space: UUID, besides row: [Tab]) -> [Tab] {
        windows.littleWindows.parked(beside: self, space: space).filter { tab in !row.contains { $0.id == tab.id } }
    }

    /// A space's row as its session left it, made without touching the one
    /// on screen: tabs with an address and no page yet, which cost next to
    /// nothing until one is looked at (see Spaces.swift).
    func loadRow(_ space: UUID) -> Parked {
        let saved = twinned(readRow(space), space: space)
        var restored = restoreRow(saved, space: space, groups: saved.groups ?? [])
        // As restoreSession has it: nothing in front after a fresh start, so
        // the space opens on an empty tab beside its pins (see enter); and a
        // tab whose place no longer reads falls to the first that isn't a pin.
        if saved.tabs.isEmpty && saved.active >= 0 {
            restored.setEmptySessionSelection(reusingPins: prefs.reusesSharedPins)
        } else if saved.active < 0 {
            restored.active = nil
        } else if restored.active == nil {
            restored.active = restored.tabs.first { $0.pin == nil }?.id ?? restored.tabs.first?.id
        }
        restored.groups = saved.groups
        twinsSoon()
        return restored
    }

    private func restoreRow(_ saved: Session.Shape, space: UUID, groups: [TabGroup]) -> Parked {
        var row: [Tab] = []
        var bySavedIndex: [Int: Tab] = [:]
        for (savedIndex, entry) in saved.tabs.enumerated() {
            // An empty page is never written; the first builds of Split View
            // on main wrote one for an empty half.
            guard let saved = URL(string: entry.url), entry.url != "about:blank" else { continue }
            // A tab still in its small window: written so a quit keeps it,
            // not made a second time while it is open.
            if let lifted = entry.lifted, windows.littleWindows.holding(lifted) != nil { continue }
            // A row read from disk is a browser or window opened afresh: with
            // pins going home, a pin comes back at the page it was pinned at,
            // wherever it had been taken since.
            let home = Browser.home(of: entry, at: saved)
            let url = prefs.pinsGoHome ? home ?? saved : saved
            let tab = Tab(services: pageServices, space: space)
            prepare(tab)
            tab.restore(url: url, title: url == saved ? entry.title : url.host ?? "", name: entry.name,
                        state: url == saved ? entry.keepsake?.state : nil)
            // Never later than now: a clock set wrong once would keep the tab forever.
            if let touched = entry.touched { tab.touch(at: min(touched, Date()), looked: entry.unseen != true) }
            tab.letGo = entry.letGo.map { min($0, Date()) }
            tab.muted = entry.muted
            tab.pin = entry.pin
            tab.pinID = entry.pin == nil ? nil : entry.pinID
            tab.twinID = entry.pin == nil ? entry.twinID : nil
            tab.listed = entry.pin != nil && entry.listed == true
            tab.home = home
            tab.groupID = entry.pin == nil && groups.contains(where: { $0.id == entry.groupID })
                ? entry.groupID : nil
            row.append(tab)
            bySavedIndex[savedIndex] = tab
        }
        let said = bySavedIndex[saved.active]?.id
        row = reconcilePins(row, space: space)
        // Pairs, whether Split View is on or not: off, they wait, as groups
        // do. Each tab in one pair at most, and only a pair that still holds.
        var restoredSplits: [TabSplit] = []
        var taken = Set<Tab.ID>()
        for saved in saved.splits {
            let members = saved.tabs.compactMap { bySavedIndex[$0] }
            guard members.count == saved.tabs.count, members.count <= TabSplit.most,
                  !members.contains(where: { taken.contains($0.id) }) else { continue }
            let pair = TabSplit(tabs: members.map(\.id), axis: saved.axis, sizes: saved.sizes,
                                focused: saved.focused.flatMap { bySavedIndex[$0]?.id },
                                lanes: saved.lanes, across: saved.across)
            guard Browser.holds(pair, in: row) else { continue }
            restoredSplits.append(pair)
            taken.formUnion(pair.tabs)
        }
        restoredSplits = withPinnedPairs(restoredSplits, in: row, space: space)
        let active = said.flatMap { id in row.contains { $0.id == id } ? id : nil }
        return Parked(tabs: row, active: active, splits: restoredSplits)
    }

    /// Another space's row put on screen in place of this one (see
    /// Spaces.swift) — empty, for one that restores its own.
    /// `blank`: with nothing in front, an empty tab is, rather than the
    /// first of the row (see frontBlank).
    func showRow(_ row: [Tab], active: Tab.ID?, splits restored: [TabSplit] = [], blank: Bool = false) {
        splits = restored
        tabs = row
        if active == nil, blank { return frontBlank() }
        activeID = active ?? row.first?.id
    }
}
