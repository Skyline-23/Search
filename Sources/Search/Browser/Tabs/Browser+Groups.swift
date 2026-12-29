import Foundation

extension Browser {
    /// A section can be made empty, then filled from a tab's menu.
    @discardableResult
    func addTabGroup(containing tab: Tab) -> UUID {
        let id = UUID()
        tabGroups.append(TabGroup(id: id, name: "Group \(tabGroups.count + 1)", collapsed: false))
        editingGroupID = id
        move(tab, toGroup: id)
        // A tab that can't be in a group (a pin, a private one) leaves none behind.
        removeEmptyGroup(id)
        writeSession(now: true)
        return id
    }

    func renameTabGroup(_ id: UUID, to name: String) {
        guard let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        tabGroups[index].name = trimmed
        writeSession(now: true)
    }

    func toggleTabGroup(_ id: UUID) {
        guard let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        tabGroups[index].collapsed.toggle()
        writeSession(now: true)
    }

    func setTabGroupColour(_ id: UUID, to colour: Int) {
        guard Spaces.colours.indices.contains(colour),
              let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        let choice: Int? = colour == 0 ? nil : colour
        guard tabGroups[index].colour != choice else { return }
        tabGroups[index].colour = choice
        writeSession(now: true)
    }

    /// Fold All Groups / Unfold All Groups, in the space's menu and the View
    /// menu, as in Arc: every group of the space on screen at once, each
    /// keeping its tabs and its place. A folded group still shows the tab in
    /// front if that is one of its own, as one folded by hand does.
    func foldAllGroups(_ fold: Bool) {
        guard tabGroups.contains(where: { $0.collapsed != fold }) else { return }
        for index in tabGroups.indices where tabGroups[index].collapsed != fold {
            tabGroups[index].collapsed = fold
        }
        writeSession(now: true)
    }

    /// Whether Fold All Groups or Unfold All Groups has anything to do.
    var canFoldAllGroups: Bool { prefs.usesTabGroups && tabGroups.contains { !$0.collapsed } }
    var canUnfoldAllGroups: Bool { prefs.usesTabGroups && tabGroups.contains { $0.collapsed } }

    func removeTabGroup(_ id: UUID) {
        guard tabGroups.contains(where: { $0.id == id }) else { return }
        for tab in tabs where tab.groupID == id { tab.groupID = nil }
        tabGroups.removeAll { $0.id == id }
        arrangeGroupedTabs()
        if editingGroupID == id { editingGroupID = nil }
        writeSession(now: true)
    }

    /// Close Group, in a group's menu: the group and every tab in it, each
    /// closed as ⌘W closes it and remembered together, so one ⌘⇧T brings
    /// the group back whole (see closedGroups, reopen(batch:)). The page on screen goes last, as
    /// with Clear, so no neighbour wakes only to be closed.
    func closeTabGroup(_ id: UUID) {
        let going = tabs.filter { $0.groupID == id }
        guard tabGroups.contains(where: { $0.id == id }),
              Tab.reviewMarkdownChanges(in: going),
              let at = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        closedTabs.groups[id] = (tabGroups[at], at)
        closingTogether(.group) { _ in
            for tab in going where !visibleTabIDs.contains(tab.id) { close(tab) }
            for tab in going where visibleTabIDs.contains(tab.id) { close(tab) }
        }
        // The group goes with its last tab; an empty one goes here.
        if tabGroups.contains(where: { $0.id == id }) { removeTabGroup(id) }
        writeSession(now: true)
    }

    func move(_ tab: Tab, toGroup id: UUID?) {
        guard tabs.contains(where: { $0.id == tab.id }), tab.pin == nil, !tab.shy, !tab.bench,
              id == nil || tabGroups.contains(where: { $0.id == id }) else { return }
        let previousGroup = tab.groupID
        guard previousGroup != id else { return }
        // A pair is one place in the row: moved into a group or out of one,
        // both halves go, and stay a pair. Dragged apart in the row, one
        // half leaves on its own (see dropTabIntoStrip).
        let partners = split(for: tab).map { pair in tabs.filter { pair.contains($0.id) && $0.id != tab.id } } ?? []
        tab.groupID = id
        for partner in partners { partner.groupID = id }
        removeEmptyGroup(previousGroup)
        arrangeGroupedTabs()
        if let id, let index = tabGroups.firstIndex(where: { $0.id == id }) {
            tabGroups[index].collapsed = false
        }
        writeSession(now: true)
    }

    /// Insert relative to a visible member, after removing the carried item.
    /// Assign the completed row once: tabs' normalization must not see a half move.
    /// One step for ⌘Z, the tabs picked with it and all (see undoableMove).
    func move(_ tab: Tab, toGroup target: GroupDropTarget, detaching: Bool = false) {
        undoableMove { carry(tab, toGroup: target, detaching: detaching) }
    }

    private func carry(_ tab: Tab, toGroup target: GroupDropTarget, detaching: Bool) {
        guard tabs.contains(where: { $0 === tab }),
              let groupIndex = tabGroups.firstIndex(where: { $0.id == target.group }) else { return }
        let moving = detaching ? [tab] : carried(with: tab)
        guard moving.allSatisfy({ $0.pin == nil && !$0.shy && !$0.bench }) else { return }
        let ids = Set(moving.map(\.id))
        var anchor: Tab?
        if let member = target.member {
            guard let found = tabs.first(where: { $0.id == member }),
                  found.groupID == target.group, found.pin == nil, !found.shy, !found.bench else { return }
            if ids.contains(member) { return }
            let pair = split(for: found).flatMap { pair in
                detaching && pair.contains(tab.id) ? nil : pair
            }
            let anchorID = target.after ? pair?.right : pair?.left
            anchor = anchorID.flatMap { id in tabs.first { $0.id == id } } ?? found
        }
        var row = tabs.filter { !ids.contains($0.id) }
        let insertion: Int
        if let anchor, let index = row.firstIndex(where: { $0 === anchor }) {
            insertion = index + (target.after ? 1 : 0)
        } else {
            insertion = row.lastIndex(where: { $0.groupID == target.group }).map { $0 + 1 }
                ?? row.firstIndex(where: { $0.pin == nil }) ?? row.count
        }
        let previous = Set(moving.compactMap(\.groupID))
        if detaching { leaveSplit(tab) }
        for member in moving { member.groupID = target.group }
        row.insert(contentsOf: moving, at: insertion)
        tabGroups[groupIndex].collapsed = false
        tabs = row
        for id in previous where id != target.group { removeEmptyGroup(id) }
        writeSession(now: true)
    }

    /// Carried out of its group and let go among the tabs in none (#1009):
    /// in front of `loose`, or after the last of them. What goes with it
    /// goes too, as into a group: the tabs picked with it, a pair whole. A
    /// group left empty goes, as with Remove from Group.
    func move(_ tab: Tab, outOfGroupBefore loose: Tab.ID?) {
        guard prefs.usesTabGroups, carried(with: tab).contains(where: { group(of: $0) != nil }) else { return }
        undoableMove { carry(tab, beforeLoose: loose) }
    }

    private func carry(_ tab: Tab, beforeLoose loose: Tab.ID?) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        let moving = carried(with: tab)
        guard moving.allSatisfy({ $0.pin == nil && !$0.bench }) else { return }
        let ids = Set(moving.map(\.id))
        var row = tabs.filter { !ids.contains($0.id) }
        let insertion = loose.flatMap { id in row.firstIndex { $0.id == id && $0.pin == nil &&
            (!prefs.usesTabGroups || group(of: $0) == nil) } }
        guard loose == nil || insertion != nil else { return }
        let previous = Set(moving.compactMap(\.groupID))
        if prefs.usesTabGroups { for member in moving { member.groupID = nil } }
        row.insert(contentsOf: moving, at: insertion ?? row.count)
        tabs = row
        if prefs.usesTabGroups { for id in previous { removeEmptyGroup(id) } }
        writeSession(now: true)
    }

    /// Reorder only among peers in the displayed section. The underlying
    /// tab row remains flat for keyboard shortcuts and the top strip.
    func move(_ tab: Tab, within group: UUID?, to index: Int) {
        let peers = tabs(in: group).filter(standsInRow)
        guard let from = peers.firstIndex(where: { $0.id == tab.id }),
              peers.indices.contains(index), from != index,
              let destination = tabs.firstIndex(where: { $0.id == peers[index].id }) else { return }
        move(tab, to: destination)
    }

    func moveTabGroup(_ id: UUID, to index: Int) {
        guard let from = tabGroups.firstIndex(where: { $0.id == id }),
              tabGroups.indices.contains(index), from != index else { return }
        tabGroups.move(fromOffsets: IndexSet(integer: from), toOffset: index > from ? index + 1 : index)
        arrangeGroupedTabs()
        writeSession(now: true)
    }

    func placeTab(_ tab: Tab, at destination: RowPlacement.Destination) {
        guard tabs.contains(where: { $0 === tab }), tab.pin == nil, !tab.bench else { return }
        switch destination {
        case .member(let target):
            guard prefs.usesTabGroups, tabGroups.contains(where: { $0.id == target.group }), !tab.shy else { return }
            move(tab, toGroup: target)
        case .loose(let anchor):
            undoableMove { carry(tab, beforeLoose: anchor) }
        }
    }

    /// The row in the order it is shown: the pins, each group's tabs in the
    /// groups' order, then the tabs in none. The one place that order is
    /// made, run after every change to the row (see `tabs`) and to a group.
    /// Nothing while groups are off: the row stays as you left it.
    func arrangeGroupedTabs(_ on: Bool? = nil) {
        guard on ?? prefs.usesTabGroups else { return }
        let representatives = displayedTabs
        let pins = representatives.filter { $0.pin != nil }
        let buckets = grouping(representatives)
        let grouped = tabGroups.flatMap { buckets[$0.id] ?? [] }
        let ungrouped = buckets[nil] ?? []
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pairs = prefs.splitView ? Dictionary(splits.map { ($0.left, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let order = (pins + grouped + ungrouped).flatMap { tab -> [Tab] in
            guard let pair = pairs[tab.id] else { return [tab] }
            return pair.tabs.compactMap { byID[$0] }
        }
        // Setting the row runs this again, which then finds nothing to do.
        guard !order.elementsEqual(tabs, by: { $0.id == $1.id }) else { return }
        tabs = order
    }

    /// The group a tab is shown in: none for a pin, or for a group this space
    /// doesn't have, which is shown with the loose tabs rather than lost.
    func group(of tab: Tab) -> UUID? {
        guard tab.pin == nil, let id = tab.groupID, tabGroups.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    func tabs(in group: UUID?) -> [Tab] {
        grouped()[group] ?? []
    }

    private func grouped() -> [UUID?: [Tab]] {
        if let groupedRow, groupedRow.membership == Tab.membership { return groupedRow.buckets }
        let buckets = grouping(tabs)
        groupedRow = (Tab.membership, buckets)
        return buckets
    }

    /// The loose tabs among `row`, by the group each is shown in (nil for
    /// none), in one walk of it: `group(of:)` looks through every group.
    func grouping(_ row: [Tab]) -> [UUID?: [Tab]] {
        let known = Set(tabGroups.map(\.id))
        var buckets: [UUID?: [Tab]] = [:]
        for tab in row where tab.pin == nil {
            let id = tab.groupID.flatMap { known.contains($0) ? $0 : nil }
            buckets[id, default: []].append(tab)
        }
        return buckets
    }

    /// A folded group shows its name alone — and the tab you are on, if it
    /// is in there, so the page on screen always has its place in the row.
    func visibleTabs(in group: TabGroup) -> [Tab] {
        visible(group, among: tabs(in: group.id), off: pairedOff)
    }

    func visible(_ group: TabGroup, among members: [Tab], off: Set<Tab.ID>) -> [Tab] {
        let shown = members.filter { !off.contains($0.id) }
        return group.collapsed ? shown.filter { $0.id == (activeSplit?.left ?? activeID) } : shown
    }

    /// A group lasts as long as its tabs: the last one gone, it goes too.
    func removeEmptyGroup(_ id: UUID?) {
        guard let id, !tabs.contains(where: { $0.groupID == id }) else { return }
        tabGroups.removeAll { $0.id == id }
        if editingGroupID == id { editingGroupID = nil }
    }
}
