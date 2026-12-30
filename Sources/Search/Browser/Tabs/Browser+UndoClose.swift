import WebKit

extension Browser {
    var canUndoClose: Bool { windows.undo.canReopen(in: self) }

    /// ⌘Z, just after a close: what ⇧⌘T would bring back, once.
    func undoClose() {
        windows.undo.clear()
        reopen()
    }

    enum CloseKind {
        case clear, group, tabs
    }

    struct Ghost: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        let title: String
        let index: Int
        let groupID: UUID?
        /// When it was closed, to weigh against a window closed since.
        var at = Date()
        /// The other page of the pair it was in, and whether it was on that
        /// page's left: ⇧⌘T puts it back beside it, while that page is alone.
        var partner: Tab.ID? = nil
        var onLeft = false
        /// The tab it was, so a pair closed together finds its other half
        /// again when both come back (see reopen(batch:)).
        var was: Tab.ID? = nil
        /// The bulk close it went with: one ⇧⌘T brings back the whole of it.
        var batch: UUID? = nil
        var kind: CloseKind = .clear
        /// The tab you were on, which comes back in front.
        var front = false
        /// Silenced by hand when it closed, so it comes back the same way.
        var muted = false
        /// The page's own history when it closed (Tab.keepsake): ⇧⌘T puts
        /// it back with Back, Forward and where it was scrolled to, as Safari
        /// and Chrome do. Held only here, gone with the ghost.
        var keepsake: Keepsake? = nil
        /// The name you gave the tab: ⇧⌘T brings it back named, and the
        /// closed list calls it what its tab did.
        var name: String? = nil

        var label: String { name ?? (title.isEmpty ? Address.pretty(url) : title) }
    }

    /// WebKit's interactionState is opaque; boxed so a Ghost still compares.
    /// WebKit's interaction state stays on the main actor, including when
    /// the enclosing session goes to the writer. Only its identity is needed
    /// for equality, and Session.Entry omits the state from its coding keys.
    @MainActor
    final class Keepsake: Equatable {
        let state: AnyObject
        private let identity: ObjectIdentifier

        init(state: Any) {
            self.state = state as AnyObject
            identity = ObjectIdentifier(self.state)
        }

        nonisolated static func == (a: Keepsake, b: Keepsake) -> Bool { a.identity == b.identity }
    }

    /// ⌘⇧T. Back into the row at the place it left.
    func reopen() {
        // A window closed after the last tab was: the window comes back, as
        // in Safari and Chrome (see Windows.swift).
        if let window = windows.lastClosedAt, window > (ghosts.last?.at ?? .distantPast), windows.reopenWindow() { return }
        guard let ghost = ghosts.last else { return }
        reopen(ghost)
    }

    /// Each bulk close has one place in History, however many tabs it held.
    var recentlyClosed: [Ghost] {
        var batches = Set<UUID>()
        return ghosts.reversed().filter { ghost in
            guard let batch = ghost.batch else { return true }
            return batches.insert(batch).inserted
        }
    }

    func closedTitle(for ghost: Ghost) -> String {
        guard let batch = ghost.batch else { return ghost.label }
        let count = ghosts.filter { $0.batch == batch }.count
        switch ghost.kind {
        case .group: return "Closed Group"
        case .clear: return count == 1 ? "Cleared Tab" : "\(count) Cleared Tabs"
        case .tabs: return count == 1 ? "Closed Tab" : "\(count) Closed Tabs"
        }
    }

    /// Whole windows closed while another stayed open, this profile's own,
    /// newest first — History's "Multiple Tabs (N)" rows (see ClosedWindows).
    var recentlyClosedWindows: [ClosedWindows.Entry] {
        windows.journals.closed.all(profileID: profileID)
    }

    /// A History row's click: the window back, tabs and pins where they were.
    @MainActor func restoreClosedWindow(_ id: UUID) {
        windows.journals.closed.restore(id, in: windows)
    }

    /// What ⇧⌘T brings back: one bulk close, or the last tab or window.
    var reopenTitle: String {
        guard let last = ghosts.last, last.batch != nil,
              (windows.lastClosedAt ?? .distantPast) <= last.at else { return "Reopen Closed Tab" }
        return "Reopen \(closedTitle(for: last))"
    }

    /// Everything one bulk close closed, back as it was: each tab
    /// at its place, the newest closed first, so each goes into the row as
    /// it stood just before that tab left it; a closed group comes back
    /// with its first tab, named as it was. They come back asleep, as last
    /// session's tabs do, but for the one you were on, which comes back in
    /// front; the empty tab Clear left there goes, if nothing has been
    /// typed into it. Closed from somewhere else, a pin say, you stay there.
    private func reopen(batch: UUID) {
        let members = ghosts.filter { $0.batch == batch }
        ghosts.removeAll { $0.batch == batch }
        var back: [Tab.ID: Tab] = [:]
        var front: Tab?
        var regrouped = false
        for ghost in members.reversed() {
            // One of Search's own pages opened again since: it stays the one.
            if let own = InternalPage(url: ghost.url), pageTab(own.kind) != nil { continue }
            let tab = Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
            prepare(tab)
            let group = regroup(ghost)
            tab.groupID = group.id
            regrouped = regrouped || group.back
            tab.muted = ghost.muted
            tab.restore(url: ghost.url, title: ghost.title, name: ghost.name, state: ghost.keepsake?.state)
            tabs.insert(tab, at: safeInsertionIndex(ghost.index))
            if let was = ghost.was { back[was] = tab }
            if ghost.front { front = tab }
            // A pair cleared together: its other half came back just before,
            // beside it already. Made a pair again as it stands, not through
            // pair(), which would take the focus and wake both pages.
            if let id = ghost.partner, let partner = back[id], canSplit(tab, with: partner) {
                if let at = splits.firstIndex(where: { $0.contains(partner.id) }) {
                    // Three or four closed together: into the split the
                    // pages after it already made again.
                    var grown = splits[at]
                    if grown.insert(tab.id, beside: partner.id, before: ghost.onLeft),
                       Browser.holds(grown, in: tabs) { splits[at] = grown }
                } else {
                    let pair = TabSplit(tabs: ghost.onLeft ? [tab.id, partner.id] : [partner.id, tab.id], focused: tab.id)
                    if Browser.holds(pair, in: tabs) { splits.append(pair) }
                }
            }
        }
        if regrouped { arrangeGroupedTabs() }
        if let front { select(front) }
        if let clear = closedTabs.lastClear, clear.batch == batch, let id = clear.blank,
           let blank = tabs.first(where: { $0.id == id }), blank.isBlank, blank.draft.isEmpty, activeID != id {
            close(blank)
        }
        // Only this Clear's own undo lets its empty tab go: a Close Group
        // made after it, undone first, leaves the Clear's still to undo.
        if closedTabs.lastClear?.batch == batch { closedTabs.lastClear = nil }
        rememberSession()
    }

    /// One tab or bulk close, from the History menu.
    func reopen(_ ghost: Ghost) {
        if let batch = ghost.batch {
            reopen(batch: batch)
            return
        }
        ghosts.removeAll { $0.id == ghost.id }
        // Keep one tab of each kind of Search page. If the page is already
        // open, reopening still goes there without moving the open tab.
        if let own = InternalPage(url: ghost.url) {
            if ghost.groupID != nil, pageTab(own.kind) == nil {
                let tab = show(own, restoring: ghost)
                restoreSplit(of: tab, from: ghost)
            } else {
                show(own)
            }
            return
        }
        let tab = Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
        prepare(tab)
        let group = regroup(ghost)
        tab.groupID = group.id
        tab.muted = ghost.muted
        // Named, with or without its history (restore names it as well).
        tab.name = ghost.name
        leaving()
        tabs.insert(tab, at: safeInsertionIndex(ghost.index))
        if group.back { arrangeGroupedTabs() }
        activeID = tab.id
        editing = false
        typed = ""
        // With its history, the tab wakes as one that slept: the page it
        // was on, Back and Forward, its place on the page. Without (a page
        // still arriving when it closed), from its address.
        if let keepsake = ghost.keepsake {
            tab.restore(url: ghost.url, title: ghost.title, name: ghost.name, state: keepsake.state)
        } else {
            tab.go(to: ghost.url)
        }
        // Pair it while it still sleeps, so it wakes with its history.
        restoreSplit(of: tab, from: ghost)
        _ = tab.wake()
    }

    /// Back into its split beside the page it was beside, while that page
    /// is alone or its split has room.
    private func restoreSplit(of tab: Tab, from ghost: Ghost) {
        if let id = ghost.partner, let partner = tabs.first(where: { $0.id == id }),
           canJoin(tab, beside: partner) {
            pair(tab, with: partner, onLeft: ghost.onLeft)
        }
    }

    /// The group a tab coming back goes into: its own, while groups are on
    /// and it is there to go into. A group that went away comes back first
    /// (closedGroups), named as it was and where it was, opened; `back` says
    /// so, for the row to be arranged around it.
    func regroup(_ ghost: Ghost) -> (id: UUID?, back: Bool) {
        var back = false
        if prefs.usesTabGroups, let id = ghost.groupID, !tabGroups.contains(where: { $0.id == id }),
           let closed = closedTabs.groups.removeValue(forKey: id) {
            var group = closed.group
            group.collapsed = false
            tabGroups.insert(group, at: min(closed.at, tabGroups.count))
            back = true
        }
        let id = prefs.usesTabGroups && tabGroups.contains(where: { $0.id == ghost.groupID }) ? ghost.groupID : nil
        return (id, back)
    }

    func remember(_ tab: Tab, at index: Int, partner: Tab.ID? = nil, onLeft: Bool = false) {
        // Search's own pages have no address, only their search:// one: kept
        // by that, so ⇧⌘T after closing History brings History back rather
        // than the tab closed before it.
        guard !tab.shy, let url = tab.address ?? tab.page?.url else { return }
        // The last tab takes its group with it. Keep the group for ⇧⌘T,
        // whether this is a single close or the last tab of a bulk close.
        if let id = group(of: tab), tabs(in: id).count == 1,
           let at = tabGroups.firstIndex(where: { $0.id == id }) {
            closedTabs.groups[id] = (tabGroups[at], at)
        }
        ghosts.append(Ghost(url: url, title: tab.title, index: index, groupID: tab.groupID,
                            partner: partner, onLeft: onLeft, was: tab.id, batch: closedTabs.batching?.id,
                            kind: closedTabs.batching?.kind ?? .clear, muted: tab.muted,
                            keepsake: tab.keepsake.map(Keepsake.init), name: tab.name))
        if let id = ghosts.last?.id { windows.undo.closed(id, in: self) }
        // Twelve steps back, a Clear counting as one: its tabs come back
        // together or not at all, however many there were.
        var steps = Set<UUID>()
        let count = ghosts.reduce(0) { total, ghost in
            guard let batch = ghost.batch else { return total + 1 }
            return steps.insert(batch).inserted ? total + 1 : total
        }
        if count > 12, let oldest = ghosts.first {
            if let batch = oldest.batch { ghosts.removeAll { $0.batch == batch } } else { ghosts.removeFirst() }
        }
        closedTabs.groups = closedTabs.groups.filter { id, _ in ghosts.contains { $0.groupID == id } }
    }

    /// Recently Closed is a list of where you have been, too: cleared with
    /// the history, the tabs closed since `cutoff` (nil: all of them) go
    /// from History › Recently Closed, ⇧⌘T and ⌘Z (#749). A bulk close goes
    /// whole if any of it was in the range, as it comes back whole.
    func forgetClosed(since cutoff: Date?) {
        let gone = ghosts.filter { ghost in cutoff.map { ghost.at >= $0 } ?? true }
        guard !gone.isEmpty else { return }
        let batches = Set(gone.compactMap(\.batch))
        let ids = Set(gone.map(\.id))
        ghosts.removeAll { ids.contains($0.id) || $0.batch.map(batches.contains) == true }
        windows.undo.forgetExpiredClose(in: self)
        closedTabs.groups = closedTabs.groups.filter { id, _ in ghosts.contains { $0.groupID == id } }
    }
}
