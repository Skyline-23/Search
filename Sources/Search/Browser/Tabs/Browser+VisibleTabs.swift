import Foundation

extension Browser {
    var activeSplit: TabSplit? {
        guard prefs.splitView, let activeID else { return nil }
        return splits.first { $0.contains(activeID) }
    }

    /// The pair a tab is in, while Split View is on. Turned off, pairs are
    /// kept, as groups are, and nothing acts on them until it is back on.
    func split(for tab: Tab) -> TabSplit? {
        guard prefs.splitView else { return nil }
        return splits.first { $0.contains(tab.id) }
    }

    /// Whether a tab has a place of its own in the row: any tab but a
    /// pair's later pages, which share the first one's.
    func standsInRow(_ tab: Tab) -> Bool {
        split(for: tab).map { $0.left == tab.id } ?? true
    }

    /// The pairs' later pages, which stand in no place of their own: the
    /// tabs `standsInRow` turns away, all at once, for walks of the whole row
    /// that would otherwise look every tab up in every pair.
    var pairedOff: Set<Tab.ID> {
        guard prefs.splitView else { return [] }
        var ids = Set<Tab.ID>()
        for pair in splits { for id in pair.tabs where id != pair.left { ids.insert(id) } }
        return ids
    }

    var hiddenRowIDs: Set<Tab.ID> { hiddenRowIDs(including: pairedOff) }

    func hiddenRowIDs(including paired: Set<Tab.ID>) -> Set<Tab.ID> {
        var off = paired
        if let active, active.isFloatingPlaceholder, !splits.contains(where: { $0.contains(active.id) }) {
            off.insert(active.id)
        }
        return off
    }

    var displayedTabs: [Tab] {
        let off = hiddenRowIDs
        guard !off.isEmpty else { return tabs }
        return tabs.filter { !off.contains($0.id) }
    }

    var visibleTabIDs: Set<Tab.ID> {
        guard let activeID else { return [] }
        guard let pair = activeSplit else { return [activeID] }
        return Set(pair.tabs)
    }

    /// Whether a pair can stand as it is in a row: all its tabs there, next
    /// to each other in its order, of one kind and one group, and either
    /// none pinned or all pinned together in one shape (see pin).
    /// A pair kept while Split View was off may have come apart since.
    static func holds(_ pair: TabSplit, in row: [Tab]) -> Bool {
        let places = pair.tabs.compactMap { id in row.firstIndex { $0.id == id } }
        guard pair.tabs.count >= 2, places.count == pair.tabs.count, let first = places.first,
              places == Array(first..<first + places.count) else { return false }
        let members = places.map { row[$0] }
        let lead = members[0]
        return members.allSatisfy { tab in
            let pinnedAlike = tab.pin == nil
                ? lead.pin == nil
                : lead.pin != nil && tab.listed == lead.listed && tab.everywhere == lead.everywhere
            return pinnedAlike && !tab.bench && tab.shy == lead.shy && tab.groupID == lead.groupID
        }
    }

    var allowsTabSwitcher: Bool {
        !welcoming && !reviewing && styling == nil && !bookmarksOpen && !veiling && !summoning &&
        !makingSpace && !peekInFront && editingTab == nil && asking == nil && offering == nil &&
        cardOffering == nil && suggestionShown == nil
    }
}
