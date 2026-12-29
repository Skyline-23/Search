import Foundation

extension Browser {
    // MARK: - pins, the same in every window

    /// What makes this row's pinned tabs pins, in their order.
    func pinDefs(_ row: [Tab]) -> [PinDef] {
        row.compactMap { tab -> PinDef? in
            guard let letter = tab.pin, !tab.shy else { return nil }
            if tab.pinID == nil { tab.pinID = UUID() }
            Browser.settlePinTitle(tab)
            return PinDef(id: tab.pinID ?? UUID(), letter: letter,
                          home: (tab.home ?? tab.pending ?? tab.address)?.absoluteString ?? "",
                          title: tab.pinTitle ?? tab.title, name: tab.name, listed: tab.listed ? true : nil,
                          folder: tab.listed && !tab.everywhere ? tab.pinFolder : nil,
                          pair: pinnedPair(of: tab)?.id, titled: tab.pinTitle == nil ? nil : true,
                          shape: pinnedPair(of: tab).flatMap { pair in
                              // One kept in every space has its sizes too,
                              // side by side or not: every space makes it
                              // from the pins (#2663).
                              pair.left == tab.id && (!pair.isFlat || tab.everywhere)
                                  ? PairShape(axis: pair.axis, lanes: pair.lanes, sizes: pair.sizes, across: pair.across) : nil
                          })
        }
    }

    /// A pin's own title (Tab.pinTitle), taken from its page only while it
    /// has none worth keeping: none yet, or the host that stood in for the
    /// page's title, and the pin is showing the page it was pinned at.
    /// Anything else it has — a name brought in from Arc or Zen, the
    /// page's title when pinned — stays, wherever the pin goes.
    static func settlePinTitle(_ tab: Tab) {
        let had = tab.pinTitle ?? ""
        guard had.isEmpty || had == tab.home?.host || had == tab.home?.absoluteString else { return }
        guard !tab.asleep, !tab.title.isEmpty, let home = tab.home, let here = tab.address,
              Browser.samePage(home, here) else { return }
        tab.pinTitle = tab.title
    }

    /// The pairs pinned together (see pin) as pins.json has them, for
    /// a row whose pins were just matched to it: one for each set of pins
    /// sharing a pair that don't already stand together, and still hold.
    /// So a pair pinned in one window is a pair in the others too.
    func pinnedPairs(in row: [Tab], space: UUID, besides kept: [TabSplit]) -> [TabSplit] {
        let showing = prefs.showsSharedPins
        let defs = Pins.row(own: windows.pins.defs(space), shared: showing ? windows.pins.shared(profileID) : [], showing: showing)
        let taken = Set(kept.flatMap(\.tabs))
        var made: [TabSplit] = []
        var seen = Set<UUID>()
        for def in defs {
            guard let id = def.pair, seen.insert(id).inserted else { continue }
            let members = defs.filter { $0.pair == id }.compactMap { member in row.first { $0.pinID == member.id } }
            let shape = defs.first { $0.pair == id && $0.shape != nil }?.shape
            var pair = TabSplit(id: id, tabs: members.map(\.id), axis: shape?.axis ?? .horizontal,
                                sizes: shape?.sizes, lanes: shape?.lanes, across: shape?.across)
            // One every space shows has its shares as pins.json has them:
            // written from a split already made, three or four can move by a
            // hair when clamped again (TabSplit.clamp), and the spaces wrote
            // them back and forth at every visit (#2663). Only shares the
            // clamp keeps, to a hair; any others are clamped as ever.
            if let shape, members.allSatisfy(\.everywhere), pair.axis == shape.axis, pair.lanes == shape.lanes,
               Browser.alike(pair.sizes, shape.sizes), Browser.alike(pair.across, shape.across) {
                pair.sizes = shape.sizes
                pair.across = shape.across
            }
            guard members.count >= 2, members.count <= TabSplit.most,
                  !members.contains(where: { taken.contains($0.id) }),
                  Browser.holds(pair, in: row) else { continue }
            made.append(pair)
        }
        return made
    }

    /// Two lists of shares the same but for rounding: what a second
    /// TabSplit.clamp moves shares already clamped by (see pinnedPairs).
    private static func alike(_ made: [Double], _ written: [Double]) -> Bool {
        made.count == written.count && zip(made, written).allSatisfy { abs($0 - $1) < 1e-9 }
    }

    /// A row's splits with the pairs pinnedPairs finds added, and each
    /// pinned Split View every space shows made again from pins.json
    /// (#2663): the same in every space, its id, its pages in their order,
    /// its layout and sizes, so a divider moved or Separate Split Tabs in
    /// one space is so in all of them, and no space writes back a split of
    /// its own making. Each space keeps only the page it last focused, and
    /// the split its place among the row's, so one that didn't change is
    /// the same as before (⌘Z still goes back over it). A split of the
    /// space's own pins, or of tabs, stays as the row has it.
    func withPinnedPairs(_ kept: [TabSplit], in row: [Tab], space: UUID) -> [TabSplit] {
        let everywhere = { (pair: TabSplit) in
            pair.tabs.allSatisfy { id in row.first { $0.id == id }.map { $0.pin != nil && $0.everywhere } == true }
        }
        var made = pinnedPairs(in: row, space: space, besides: kept.filter { !everywhere($0) })
        let settled = kept.compactMap { pair -> TabSplit? in
            guard everywhere(pair) else { return pair }
            guard let lead = pair.tabs.first, let at = made.firstIndex(where: { $0.contains(lead) }) else { return nil }
            var again = made.remove(at: at)
            again.focused = pair.focused.flatMap { again.contains($0) ? $0 : nil }
            return again
        }
        return settled + made
    }

    /// A row with the space's pins as they are now: this window's own tab
    /// for each, relettered and in order, one made asleep at its page for a
    /// pin new to this window, and the tab of a pin taken away closed. A
    /// pinned tab from before pins had ids is matched by letter and page,
    /// then by place.
    func reconcilePins(_ row: [Tab], space: UUID) -> [Tab] {
        let showing = prefs.showsSharedPins
        let shared = showing ? windows.pins.shared(profileID) : []
        let sharedIDs = Set(shared.map(\.id))
        let defs = Pins.row(own: windows.pins.defs(space), shared: shared, showing: showing)
        var pinned = row.filter { $0.pin != nil && !$0.shy }
        let loose = row.filter { $0.pin == nil || $0.shy }
        var out: [Tab] = []
        for def in defs {
            let found = pinned.first { $0.pinID == def.id }
                ?? pinned.first { $0.pinID == nil && $0.pin == def.letter && ($0.home?.absoluteString ?? "") == def.home }
                ?? pinned.first { $0.pinID == nil }
            let tab: Tab
            if let found {
                pinned.removeAll { $0 === found }
                tab = found
            } else {
                tab = Tab(services: pageServices, configuration: pageServices.configuration(space: space))
                prepare(tab)
                tab.restore(url: URL(string: def.home) ?? URL(string: "about:blank")!, title: def.title, name: def.name)
            }
            tab.pinID = def.id
            tab.everywhere = sharedIDs.contains(def.id)
            if tab.pin != def.letter { tab.pin = def.letter }
            if tab.name != def.name { tab.name = def.name }
            if def.titled == true { tab.pinTitle = def.title }
            if tab.listed != (def.listed == true) { tab.listed = def.listed == true }
            tab.pinFolder = def.folder
            tab.home = URL(string: def.home)
            out.append(tab)
        }
        for gone in pinned { gone.close() }
        // In the order they were written, which already holds it; a file
        // put together by hand, or an import, may not. With pin folders on,
        // the rows in the order their folders draw them.
        let tiered = Browser.tiered(out) + loose
        return prefs.pinFolders ? Browser.arrangedPins(tiered, folders: windows.pins.folders(space)) : tiered
    }

    /// Another window changed a space's pins: this window's row there follows.
    func pinsChanged(in space: UUID) {
        guard regularWindow, !retired else { return }
        if space == spaceID {
            // Drawn again even when only a pin's letter or name changed.
            objectWillChange.send()
            let row = reconcilePins(tabs, space: space)
            if row.map(\.id) != tabs.map(\.id) { tabs = row }
            if !tabs.contains(where: { $0.id == activeID }) {
                activeID = tabs.first { $0.pin == nil }?.id ?? tabs.first?.id
                if activeID == nil { newTab() }
            }
            splits.removeAll { pair in
                !pair.tabs.allSatisfy { id in tabs.contains { $0.id == id } }
            }
            splits = withPinnedPairs(splits, in: tabs, space: space)
            writeRow(spaceID, session(tabs, active: activeID, groups: tabGroups, splits: splits), now: false)
        } else if var row = parked[space] {
            row.tabs = reconcilePins(row.tabs, space: space)
            row.splits.removeAll { pair in
                !pair.tabs.allSatisfy { id in row.tabs.contains { $0.id == id } }
            }
            row.splits = withPinnedPairs(row.splits, in: row.tabs, space: space)
            if let active = row.active, !row.tabs.contains(where: { $0.id == active }) {
                row.active = row.tabs.first { $0.pin == nil }?.id ?? row.tabs.first?.id
            }
            parked[space] = row
        }
    }

    /// The shared pins ahead of the space's own, squares ahead of rows (see
    /// Browser.tiered): a drag or a Show as Row that crossed the line goes
    /// back to its side of it, where pins.json, every other space and the
    /// next launch have it.
    func keepBlocks() {
        let pinned = tabs.filter { $0.pin != nil && !$0.shy }
        let loose = tabs.filter { $0.pin == nil || $0.shy }
        let blocked = Browser.tiered(pinned.filter(\.everywhere) + pinned.filter { !$0.everywhere })
        if !blocked.elementsEqual(pinned, by: { $0.id == $1.id }) { tabs = blocked + loose }
    }

    /// The shared pins changed, here or in another window: every row this
    /// window holds follows, the one on screen and every space parked.
    func sharedPinsChanged() {
        for space in Array(parked.keys) { pinsChanged(in: space) }
        pinsChanged(in: spaceID)
    }

    /// Pin menu › Keep in Every Space: this space's pin, shown by every
    /// space from now on, after the shared ones. This tab stays as it is;
    /// the other spaces make theirs, asleep at the pin's page. A pinned
    /// Split View goes whole, its pages in their order, with its layout and
    /// sizes (#2663).
    func shareEverywhere(_ tab: Tab) {
        guard prefs.showsSharedPins, tab.pin != nil, !tab.everywhere, !tab.shy else { return }
        writeSession(now: true)
        let pair = pinnedPair(of: tab)
        let members = pair.map { pair in pair.tabs.compactMap { id in tabs.first { $0.id == id } } } ?? [tab]
        let ids = members.compactMap(\.pinID)
        guard !ids.isEmpty, ids.count == members.count else { return }
        var moved = (own: windows.pins.defs(spaceID), shared: windows.pins.shared(profileID))
        for id in ids { moved = Pins.share(id, own: moved.own, shared: moved.shared) }
        // The split's shape on its first pin before any row hears of it: made
        // again from the pins (see withPinnedPairs), a split side by side,
        // whose shape a space's own pins don't keep, would come out even.
        if let pair, let first = moved.shared.firstIndex(where: { $0.id == ids[0] }) {
            moved.shared[first].shape = PairShape(axis: pair.axis, lanes: pair.lanes, sizes: pair.sizes, across: pair.across)
        }
        // The shared list first: in between, the pin is in both lists, which
        // Pins.row counts once, so every other window keeps its tab for it.
        // The other way round it was in neither, and they closed theirs.
        windows.pins.setShared(moved.shared, from: self)
        windows.pins.set(spaceID, moved.own, from: self)
        sharedPinsChanged()
        writeSession(now: true)
    }

    /// Pin menu › Only in This Space: a shared pin kept by this space alone,
    /// first among its own. The other spaces close theirs. A pinned Split
    /// View comes back whole, in its order (#2663).
    func keepHere(_ tab: Tab) {
        guard tab.everywhere, tab.pinID != nil else { return }
        // Written first, as shareEverywhere does: a split every space shows
        // is made again from the pins just below, and a divider moved or
        // Separate Split Tabs a moment ago, not yet written, would be undone.
        writeSession(now: true)
        let members = pinnedPair(of: tab).map { pair in pair.tabs.compactMap { id in tabs.first { $0.id == id } } } ?? [tab]
        var moved = (own: windows.pins.defs(spaceID), shared: windows.pins.shared(profileID))
        // The last page first: each goes first among the space's own, ahead
        // of the one after it.
        for id in members.compactMap(\.pinID).reversed() { moved = Pins.unshare(id, own: moved.own, shared: moved.shared) }
        windows.pins.set(spaceID, moved.own, from: self)
        windows.pins.setShared(moved.shared, from: self)
        sharedPinsChanged()
        writeSession(now: true)
    }
}
