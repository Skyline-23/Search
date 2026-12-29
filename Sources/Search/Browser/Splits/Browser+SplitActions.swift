import Foundation

extension Browser {
    // MARK: - tabs

    /// A pin can be split with: its page goes into the pair as a tab of its
    /// own, and the pin stays where it is (see splittable).
    func canSplit(_ first: Tab, with second: Tab) -> Bool {
        prefs.splitView && first.id != second.id && !first.bench && !second.bench
            && first.shy == second.shy
            && tabs.contains(where: { $0.id == first.id })
            && tabs.contains(where: { $0.id == second.id })
    }

    /// The splits as they were before a move, put back by ⌘Z (see
    /// MoveUndo.undoMove). The property itself is private to this file, so
    /// its extension in MovePicked.swift asks here.
    func restoreSplits(_ saved: [TabSplit]) {
        splits = saved
    }

    /// Whether `tab` can go beside `target` on screen: into the split
    /// `target` is in, while it has room, or as a pair with it. Moving
    /// within its own split is always room enough.
    func canJoin(_ tab: Tab, beside target: Tab) -> Bool {
        guard canSplit(tab, with: target) else { return false }
        guard let there = split(for: target) else { return true }
        return there.contains(tab.id) || !there.isFull
    }

    /// Zen's rule for pins: a pin never goes into a pair — it keeps its
    /// place among the pins, in every window (Pins.swift) — but its page
    /// does, as a tab of its own beside the other page. Anything else is
    /// itself. The page that goes is the one the pin had, as it is: a copy
    /// loaded from its address lost what was typed into it, how far it
    /// was scrolled and whatever a web app keeps only in the page (#1573).
    /// The pin gets a fresh tab, asleep at the page it was pinned at, as
    /// ⌘-click on a pin that has wandered gives it one (handOverPin); a
    /// pin of a pinned split keeps its place in that split with it.
    /// `bothPins`: the pair is of two pins, which stay pins as one pinned
    /// split (see pair).
    private func splittable(_ tab: Tab, bothPins: Bool = false) -> Tab {
        guard !bothPins, tab.pin != nil, let home = tab.home ?? tab.address,
              let fresh = handOverPin(tab, home: home, at: tabs.count) else { return tab }
        fresh.restore(url: home, title: fresh.pinTitle ?? (Browser.samePage(home, tab.address) ? tab.title : ""),
                      name: fresh.name)
        replaceSplitMember(tab.id, with: fresh.id)
        return tab
    }

    /// `dragged` beside `target`, on its left or right. With `target`
    /// already in a split that has room, `dragged` joins it there and the
    /// pages are made even; alone, the two make a pair. `joining` false
    /// takes `target` out of its split first, for a pair of exactly these
    /// two (see pairPickedTabs). `dragged` leaves any split it was in.
    func pair(_ dragged: Tab, with target: Tab, onLeft: Bool, joining: Bool = true) {
        pair(dragged, with: target, on: onLeft ? .left : .right, joining: joining)
    }

    /// `dragged` on `edge` of `target`, as Arc lays a tab let go on a
    /// page's side: left or right of it side by side, above or below it
    /// stacked (TabSplit.insert(_:beside:on:)). The rest as `pair` above.
    /// `whole`: on that edge of the whole split `target` is in, not of the
    /// page alone (see dropsOnWholeSplit). One step for ⌘Z, as a move is.
    func pair(_ dragged: Tab, with target: Tab, on edge: TabSplit.Edge, joining: Bool = true, whole: Bool = false) {
        undoableMove(.split) {
            pairNow(dragged, with: target, on: edge, joining: joining, whole: whole)
        }
    }

    private func pairNow(_ dragged: Tab, with target: Tab, on edge: TabSplit.Edge,
                         joining: Bool, whole: Bool) {
        let onLeft = edge.before
        guard joining ? canJoin(dragged, beside: target) : canSplit(dragged, with: target) else { return }
        if whole, let there = split(for: target), !there.contains(dragged.id), !there.takesWhole(edge) { return }
        if floating == dragged.id || floating == target.id { land() }
        // Two unshared pins paired together stay pins, as one pinned split
        // (always rows, since a square has room for one page). A pin paired
        // with anything else sends its page into the pair as a tab of its
        // own, and starts again at home (see splittable).
        let bothPins = dragged.pin != nil && target.pin != nil
            && !dragged.everywhere && !target.everywhere
        let dragged = splittable(dragged, bothPins: bothPins)
        let target = splittable(target, bothPins: bothPins)
        // One pinned split, one kind: a square, or with the rows on, rows.
        if bothPins, dragged.listed != target.listed { setListed(dragged, target.listed) }
        leaveSplit(dragged)
        if !joining { leaveSplit(target) }
        let oldGroup = dragged.groupID
        dragged.groupID = target.groupID
        var row = tabs.filter { $0.id != dragged.id }
        guard let index = row.firstIndex(where: { $0.id == target.id }) else { return }
        row.insert(dragged, at: onLeft ? index : index + 1)
        let members: [Tab.ID]
        if let at = splits.firstIndex(where: { $0.contains(target.id) }) {
            if whole {
                splits[at].insert(dragged.id, onWhole: edge)
            } else {
                splits[at].insert(dragged.id, beside: target.id, on: edge)
            }
            splits[at].focused = dragged.id
            members = splits[at].tabs
            // In the row, the pages stand in the split's order, lane by lane.
            row = Browser.aligned(row, to: splits[at])
        } else {
            let left = onLeft ? dragged : target
            let right = onLeft ? target : dragged
            splits.append(TabSplit(tabs: [left.id, right.id], axis: edge.across ? .horizontal : .vertical,
                                   focused: dragged.id))
            members = [left.id, right.id]
        }
        tabs = row
        removeEmptyGroup(oldGroup)
        focusPane(dragged)
        for pane in tabs where members.contains(pane.id) && !pane.isBlank {
            if !pane.wake() { pane.revive() }
        }
        rememberSession()
    }

    /// A whole split carried onto a page (or a page of another split), as
    /// one: the two made one split, the carried one on `edge` of what is on
    /// screen, each keeping its own layout as far as one split can hold
    /// both (TabSplit.combine). Nil when they can't: more than four pages,
    /// a pin, a private tab beside an ordinary one, or a layout three deep.
    func groupDrop(_ source: Tab, onto target: Tab, on edge: TabSplit.Edge) -> TabSplit? {
        guard let carried = split(for: source), !carried.contains(target.id) else { return nil }
        let there = split(for: target) ?? TabSplit(tabs: [target.id])
        let pages = (carried.tabs + there.tabs).compactMap { id in tabs.first { $0.id == id } }
        guard pages.count == carried.tabs.count + there.tabs.count,
              pages.allSatisfy({ $0.pin == nil && !$0.bench && $0.shy == source.shy }) else { return nil }
        return TabSplit.combine(there, carried, on: edge)
    }

    /// The sides of `target` (or of its whole split) a carried split can go.
    func groupDropSides(_ source: Tab, onto target: Tab) -> Set<TabSplit.Edge> {
        Set(TabSplit.Edge.allCases.filter { groupDrop(source, onto: target, on: $0) != nil })
    }

    /// Let go (see groupDrop): the two splits one, where the page let go on
    /// stands in the row, the carried one's pages focused.
    func dropGroup(_ source: Tab, onto target: Tab, on edge: TabSplit.Edge) {
        guard prefs.splitView, var made = groupDrop(source, onto: target, on: edge),
              let carried = split(for: source) else { return }
        if let floating, made.contains(floating) { land() }
        let there = split(for: target)
        made.focused = source.id
        let group = target.groupID
        var oldGroups = Set<UUID>()
        for tab in tabs where carried.contains(tab.id) {
            if let old = tab.groupID, old != group { oldGroups.insert(old) }
            tab.groupID = group
        }
        splits.removeAll { $0.id == carried.id || $0.id == there?.id }
        let kept = TabSplit(id: there?.id ?? UUID(), tabs: made.tabs, axis: made.axis, sizes: made.sizes,
                            focused: made.focused, lanes: made.lanes, across: made.across)
        splits.append(kept)
        // In the row, all of them where the page let go on stood.
        var row = tabs.filter { !carried.contains($0.id) }
        if let at = row.firstIndex(where: { kept.contains($0.id) }) {
            row.insert(contentsOf: tabs.filter { carried.contains($0.id) }, at: at)
        }
        tabs = Browser.aligned(row, to: kept)
        for old in oldGroups { removeEmptyGroup(old) }
        focusPane(source)
        for pane in tabs where kept.contains(pane.id) && !pane.isBlank {
            if !pane.wake() { pane.revive() }
        }
        rememberSession()
    }

    /// A tab carried onto a page of a split it isn't in goes on an edge of
    /// the whole split, as one place, rather than into the page under the
    /// hand. Moved within its own split, it goes beside that page.
    func dropsOnWholeSplit(_ dragged: Tab, onto target: Tab) -> Bool {
        split(for: target).map { !$0.contains(dragged.id) } ?? false
    }

    /// `row` with a split's pages, next to each other where its first was,
    /// in the split's own order.
    static func aligned(_ row: [Tab], to pair: TabSplit) -> [Tab] {
        let members = pair.tabs.compactMap { id in row.first { $0.id == id } }
        guard members.count == pair.tabs.count,
              let start = row.firstIndex(where: { pair.contains($0.id) }) else { return row }
        var rest = row.filter { !pair.contains($0.id) }
        rest.insert(contentsOf: members, at: min(start, rest.count))
        return rest
    }

    /// ⌥⌘N, and Tabs › Split Current Page: on one page, an empty page
    /// beside it (or the two tabs picked, side by side); on a pair, the
    /// pair taken apart, both pages staying as tabs. The key that made the
    /// split puts it away, as ⌘T, ⌘L and ⌘K each put away what they raised
    /// (#912). It used to go to the right-hand page, which ⌃⌘→ already does.
    func splitKey() {
        if pickedSplit == nil, activeSplit != nil, let tab = active { return detachSplit(tab) }
        startSplit()
    }

    func startSplit() {
        // Two to four tabs picked in the column: those side by side.
        if pickedSplit != nil { return pairPickedTabs() }
        guard prefs.splitView, let shown = active, !shown.bench else { return }
        if let pair = activeSplit {
            if let right = tabs.first(where: { $0.id == pair.right }) { focusPane(right) }
            return
        }
        if floating == shown.id { land() }
        let current = splittable(shown)
        let right = Tab(services: pageServices, shy: current.shy,
                        configuration: current.shy ? pageServices.configuration(shy: true, space: spaceID, store: current.store)
                            : pageServices.configuration(space: spaceID))
        prepare(right)
        right.groupID = current.groupID
        guard let index = tabs.firstIndex(where: { $0.id == current.id }) else { return }
        splits.append(TabSplit(tabs: [current.id, right.id], focused: right.id))
        tabs.insert(right, at: index + 1)
        focusPane(right)
        editing = true
        typed = ""
        focusRequest += 1
        rememberSession()
    }

    /// Tabs › Add Page to Split View: with a split on screen that has
    /// room, an empty page beside the one with the keys, to its right, as
    /// ⌥⌘N puts one beside a page alone.
    func addPaneToSplit() {
        guard prefs.splitView, let pair = activeSplit, !pair.isFull, let shown = active, !shown.bench else { return }
        let right = Tab(services: pageServices, shy: shown.shy,
                        configuration: shown.shy ? pageServices.configuration(shy: true, space: spaceID, store: shown.store)
                            : pageServices.configuration(space: spaceID))
        prepare(right)
        right.groupID = shown.groupID
        guard let index = tabs.firstIndex(where: { $0.id == shown.id }),
              let at = splits.firstIndex(where: { $0.id == pair.id }) else { return }
        splits[at].insert(right.id, beside: shown.id)
        splits[at].focused = right.id
        tabs.insert(right, at: index + 1)
        focusPane(right)
        editing = true
        typed = ""
        focusRequest += 1
        rememberSession()
    }

    /// Add Page to Split View's key, when given one (#2182): on a split
    /// with room, a page more; on a page alone, or tabs picked, a split as
    /// ⌥⌘N starts one. A full split, or a split of the picked tabs' own,
    /// is left as it is: never taken apart.
    func addPaneKey() {
        if pickedSplit == nil, activeSplit != nil { return addPaneToSplit() }
        startSplit()
    }

    /// Whether Add Page to Split View has somewhere to add one.
    var canAddPane: Bool {
        guard let pair = activeSplit, let shown = active else { return false }
        return !pair.isFull && !shown.bench
    }

    /// The whole split taken apart: every page stays, as a tab of its own.
    func detachSplit(_ tab: Tab) {
        guard let index = splits.firstIndex(where: { $0.contains(tab.id) }) else { return }
        splits.remove(at: index)
        rememberSession()
    }

    /// One page out of its split, the others staying together; a split
    /// left with one page is no split, and that page is a tab again. Of a
    /// pair, the same as taking it apart.
    ///
    /// `inRow`: the page stays in the row, a tab of its own (Remove from
    /// Split View, ⌥-click, Put Away). With Split View on, one from between
    /// the others goes after the last of them, a pin after the split's
    /// other pins, so they still stand side by side in the row, as a split
    /// is written (see holds). Left between them, the split was on screen
    /// but never written: gone after a relaunch, from pins.json too, and
    /// from every space at once for one kept in every space (#2663). The
    /// first or last page leaves the row as it was, and so does any page
    /// with Split View off, where the splits only wait. Every other
    /// caller takes the page out of the row, or puts it somewhere, itself.
    func leaveSplit(_ tab: Tab, inRow: Bool = false) {
        guard let index = splits.firstIndex(where: { $0.contains(tab.id) }) else { return }
        var rest = splits[index]
        // Only with Split View on, and only a split that stood together:
        // with it off the splits wait and the column shows each page as a
        // row of its own, so a page put away must not move.
        let together = inRow && prefs.splitView && Browser.holds(rest, in: tabs)
        if rest.remove(tab.id) {
            if rest.focused == nil, let id = activeID, rest.contains(id) { rest.focused = id }
            splits[index] = rest
            if together { rearrangeTabs(Browser.aligned(tabs, to: rest)) }
        } else {
            splits.remove(at: index)
        }
        rememberSession()
    }

    /// Once a drag of the divider is over, or once an arrow key moved it:
    /// the drag itself is followed by the stage alone (see PaneStage).
    func setSplitFraction(_ id: UUID, fraction: Double) {
        guard fraction.isFinite else { return }
        setSplitSizes(id, [fraction, 1 - fraction])
    }

    /// Each lane's share at once (each page's, for pages side by side; two
    /// as a fraction), and with pages stacked, each page's share of its
    /// lane (TabSplit.across). One step for ⌘Z: the sizes it had before.
    func setSplitSizes(_ id: UUID, _ sizes: [Double], across: [Double]? = nil) {
        guard let index = splits.firstIndex(where: { $0.id == id }),
              sizes.count == splits[index].lanes.count, sizes.allSatisfy(\.isFinite) else { return }
        let sizes = TabSplit.clamp(sizes)
        var next = splits[index]
        next.sizes = sizes
        if let across, across.count == next.tabs.count, across.allSatisfy(\.isFinite) {
            for lane in next.lanes.indices {
                let range = next.places(inLane: lane)
                for (i, share) in zip(range, TabSplit.clamp(Array(across[range]))) { next.across[i] = share }
            }
        }
        guard splits[index] != next else { return }
        undoableMove(.resize) { splits[index] = next }
        rememberSession()
    }

    func focusPane(_ tab: Tab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        if let pair = split(for: tab), activeSplit?.id == pair.id {
            guard activeID != tab.id else { return }
            // Both pages of the pair are on screen: a peek that stays with
            // its tab stays over either.
            if peekTab != nil, !prefs.peekStays { closePeek() }
            // Find stays open with what it was looking for, and looks in
            // this page instead (see activeID).
            cancelTabEdit()
            summoning = false
            suggesting = nil
            credentials.looked = nil
            editing = false
            typed = tab.isBlank ? tab.draft : ""
            activeID = tab.id
            tab.touch()
            if tab.isBlank { focusRequest += 1 }
            rememberSession()
        } else {
            select(tab)
        }
    }

    /// An extension asking for a tab to be the one in front. A page of the
    /// pair on screen is in view already: the keys stay where they are, so
    /// an extension can't move typing from one page to the other.
    func activateForExtension(_ tab: Tab) {
        if let pair = activeSplit, pair.contains(tab.id) { return }
        select(tab)
    }

    /// ⌃⌘← and ⌃⌘→: the page next to it on that side, none past the ends.
    /// Of two, the page on that side.
    func focusPane(onLeft: Bool) {
        guard let pair = activeSplit, let id = activeID, let at = pair.tabs.firstIndex(of: id) else { return }
        let next = min(max(0, at + (onLeft ? -1 : 1)), pair.tabs.count - 1)
        guard let tab = tabs.first(where: { $0.id == pair.tabs[next] }) else { return }
        focusPane(tab)
    }

    /// ⌥-click on a tab, in the column, across the top or on a pin (#939):
    /// that tab beside the page on screen, as its menu's Open in Split View
    /// does, with no setting, since nothing else answers a modifier click
    /// on a tab. On the page on screen alone, an empty page beside it, as
    /// ⌥⌘N. On a half of the pair on screen, that half out of the pair and
    /// the other page left on screen, as Zen's Alt-click takes a tab out.
    /// A tab that can't go beside it (a private tab beside one that isn't,
    /// the bench's) is chosen as a plain click chooses it.
    func optionClick(_ tab: Tab) {
        clearTabSelection()
        guard prefs.splitView, let current = active, tabs.contains(where: { $0.id == tab.id }) else { return select(tab, taking: true) }
        if let pair = activeSplit, pair.contains(tab.id) {
            let other = pair.partner(of: tab.id).flatMap { id in tabs.first { $0.id == id } }
            leaveSplit(tab, inRow: true)
            if let other { select(other) }
            return
        }
        guard tab.id == current.id || canJoin(tab, beside: current) else { return select(tab, taking: true) }
        openInSplit(tab)
    }

    /// A tab's menu › Open in Split View: that tab beside the page on
    /// screen. Asked of the page on screen itself, an empty page beside it.
    func openInSplit(_ tab: Tab) {
        guard prefs.splitView, let current = active else { return }
        if tab.id == current.id { return startSplit() }
        guard split(for: tab)?.contains(current.id) != true else { return focusPane(tab) }
        guard canJoin(tab, beside: current) else { return }
        pair(tab, with: current, onLeft: false)
    }

    /// The tabs picked are already the pages of one split, all of them.
    var pickedTabsArePaired: Bool {
        let picked = pickedTabs
        guard picked.count >= 2, let pair = split(for: picked[0]) else { return false }
        return picked.allSatisfy { pair.contains($0.id) }
    }

    /// Two to four tabs picked that can go side by side: what Open 2 Tabs
    /// (3, 4) in Split View and ⌥⌘N put together. More than a split holds
    /// can't be, so the menu's item is off then and ⌥⌘N does what it does
    /// without a selection.
    var pickedSplit: [Tab]? {
        let picked = pickedTabs
        guard prefs.splitView, (2...TabSplit.most).contains(picked.count), !pickedTabsArePaired,
              picked.dropFirst().allSatisfy({ canSplit($0, with: picked[0]) }) else { return nil }
        return picked
    }

    /// Exactly two picked, of `pickedSplit`.
    var pickedPair: (left: Tab, right: Tab)? {
        guard let picked = pickedSplit, picked.count == 2 else { return nil }
        return (picked[0], picked[1])
    }

    /// The two picked tabs side by side, the first in the column on the
    /// left. Both keep their pages (nothing loads again); either one in
    /// another pair leaves it first, as a drag onto a page's edge does; a
    /// pin stays a pin and its page goes in as a tab (see splittable). The
    /// pair lands where the left one was — where the right one was when the
    /// left is a pin — and the tab asked from has the keys. The selection
    /// is done with.
    func pairPickedTabs(focus asked: Tab? = nil) {
        guard let picked = pickedSplit else { return }
        undoableMove(.split) {
            let (left, right) = (picked[0], picked[1])
            clearTabSelection()
            if left.pin != nil && right.pin == nil {
                pair(left, with: right, onLeft: true, joining: false)
            } else {
                pair(right, with: left, onLeft: false, joining: false)
            }
            // The third and fourth after them, in the column's order, each
            // beside the last page of the split (a pin as its page, let go of).
            for tab in picked.dropFirst(2) {
                guard let made = split(for: right) ?? split(for: left),
                      let last = tabs.first(where: { $0.id == made.right }) else { break }
                pair(tab, with: last, onLeft: false)
            }
            if let asked, let made = split(for: asked), activeSplit?.id == made.id {
                focusPane(asked)
            }
        }
    }

    /// The divider's menu › Swap Pages.
    /// Of three or four, the order turned round.
    func swapSplit() {
        guard let pair = activeSplit, let index = splits.firstIndex(where: { $0.id == pair.id }) else { return }
        let members = pair.tabs.compactMap { id in tabs.first { $0.id == id } }
        guard members.count == pair.tabs.count, let start = tabs.firstIndex(where: { $0.id == pair.left }) else { return }
        splits[index].reverse()
        var row = tabs.filter { !pair.contains($0.id) }
        row.insert(contentsOf: members.reversed(), at: min(start, row.count))
        tabs = row
        rememberSession()
    }

    /// A page one place left or right in its split, its share going with
    /// it (SplitControls.swift). Of a pair, the same as Swap Pages; of three
    /// or four, only it and its neighbour change places. The column follows,
    /// as it does a swap.
    func moveInSplit(_ tab: Tab, by step: Int) {
        guard let index = splits.firstIndex(where: { $0.contains(tab.id) }) else { return }
        var pair = splits[index]
        guard let at = pair.tabs.firstIndex(of: tab.id), pair.tabs.indices.contains(at + step) else { return }
        let members = pair.tabs.compactMap { id in tabs.first { $0.id == id } }
        guard members.count == pair.tabs.count, let start = tabs.firstIndex(where: { pair.contains($0.id) }) else { return }
        pair.tabs.swapAt(at, at + step)
        // Side by side, its share goes with it; stacked, the places keep
        // theirs and the pages change places in them.
        if pair.isFlat, pair.sizes.indices.contains(at), pair.sizes.indices.contains(at + step) { pair.sizes.swapAt(at, at + step) }
        splits[index] = pair
        let moved = pair.tabs.compactMap { id in members.first { $0.id == id } }
        var row = tabs.filter { !pair.contains($0.id) }
        row.insert(contentsOf: moved, at: min(start, row.count))
        tabs = row
        rememberSession()
    }

    /// The divider's menu › Even Out, or a double-click on it. One step for
    /// ⌘Z, as a divider dragged.
    func evenSplit() {
        guard let pair = activeSplit, let index = splits.firstIndex(where: { $0.id == pair.id }) else { return }
        var even = pair
        even.makeEven()
        guard even != pair else { return }
        undoableMove(.resize) { splits[index] = even }
        rememberSession()
    }

    /// The divider's menu › Close Both. Remembered as one, as Close Tabs
    /// Below is, so one ⇧⌘T brings both back as the pair they were (see
    /// reopen(batch:)); closed one by one, ⇧⌘T brought back one page alone,
    /// and a second the other, apart.
    func closeSplit() {
        guard let pair = activeSplit else { return }
        let members = pair.tabs.compactMap { id in tabs.first { $0.id == id } }
        closingTogether(.tabs) { _ in
            for tab in members { close(tab) }
        }
    }

    /// An empty page of a pair given an open tab: the tab takes its place,
    /// and the empty one goes. Chosen from the list the empty page shows.
    func fill(_ blank: Tab, with tab: Tab) {
        guard let pair = split(for: blank), blank.isBlank, tab.id != blank.id, !pair.contains(tab.id),
              !tab.bench, tab.shy == blank.shy,
              let at = tabs.firstIndex(where: { $0.id == blank.id }) else { return }
        let tab = splittable(tab)
        leaveSplit(tab)
        let oldGroup = tab.groupID
        tab.groupID = blank.groupID
        var row = tabs.filter { $0.id != tab.id }
        let place = row.firstIndex(where: { $0.id == blank.id }) ?? min(at, row.count)
        row[place] = tab
        replaceSplitMember(blank.id, with: tab.id)
        tabs = row
        removeEmptyGroup(oldGroup)
        blank.close()
        activeID = tab.id
        editing = false
        typed = ""
        if !tab.wake() { tab.revive() }
        rememberSession()
    }

    /// The next page, round from the last to the first: of two, the other.
    func focusOtherPane() {
        guard let pair = activeSplit, let id = activeID, let at = pair.tabs.firstIndex(of: id),
              let other = tabs.first(where: { $0.id == pair.tabs[(at + 1) % pair.tabs.count] }) else { return }
        focusPane(other)
    }
}
