import AppKit

extension Browser {
    /// The tabs picked in the column (⌘- or ⇧-click) that are shown, in the
    /// column's order.
    var pickedTabs: [Tab] {
        selectableTabs.filter { selectedTabIDs.contains($0.id) }
    }

    /// What Tab › Pin Tab and Pin Tab as Row (and their keys) pin: the tab
    /// in front, or, when it is one of several picked tabs that can all be
    /// pinned, every one of them, as their right-click menu does (#1692).
    func pinTargets() -> [Tab] {
        guard let tab = active else { return [] }
        guard tab.pin == nil, isPickedAmongOthers(tab) else { return [tab] }
        let picked = pickedTabs
        return picked.allSatisfy({ $0.pin == nil && $0.isWeb && !$0.shy }) ? picked : [tab]
    }

    /// One of several picked: a press on it waits for the release, as a
    /// click, rather than bringing it forward as the button goes down (see
    /// TabPress), which would drop the others before the drag could take them.
    func isPickedAmongOthers(_ tab: Tab) -> Bool {
        selectedTabIDs.contains(tab.id) && visibleSelectedTabCount > 1
    }

    /// What a drag carries: the tab and its pair, or, when it is one of
    /// several picked, every picked tab of its kind with their pairs, in the
    /// row's order. A pin carried leaves the picked tabs where they are, and
    /// a tab leaves the pins; the picked pins of the other shape (square or
    /// row) stay too, as the shapes don't mix (see joins).
    func carried(with tab: Tab) -> [Tab] {
        let picked = pickedTabs
        guard picked.count > 1, picked.contains(where: { $0.id == tab.id }) else {
            return split(for: tab).map { pair in tabs.filter { pair.contains($0.id) } } ?? [tab]
        }
        let ids = Set(picked.filter { $0.pin == nil ? tab.pin == nil : tab.pin != nil && $0.listed == tab.listed }
            .flatMap { split(for: $0)?.tabs ?? [$0.id] })
        return tabs.filter { ids.contains($0.id) }
    }

    /// The tabs as they are on screen: with groups on, the ones folded away
    /// in a group are not among them. Tab cycling and selection ranges count
    /// these; number shortcuts also give folded groups a place of their own.
    var shownTabs: [Tab] {
        guard prefs.usesTabGroups else { return displayedTabs }
        let off = hiddenRowIDs
        let buckets = currentRow.groups
        return tabs.filter { $0.pin != nil && !off.contains($0.id) }
            + tabGroups.flatMap { visible($0, among: buckets[$0.id] ?? [], off: off) }
            + (buckets[nil] ?? []).filter { !off.contains($0.id) }
    }

    /// Number shortcuts count a folded group once, even while its active tab
    /// is shown below its heading. Other tab navigation keeps using shownTabs.
    /// Number shortcuts and cycling count the same kinds of pins.
    var tabShortcutTargets: [(id: UUID, tab: Tab)] {
        let all = numberedTabs
        return prefs.tabKeyPins == .all && !hidesPins ? all : all.filter { countsForTabKeys($0.tab) }
    }

    /// Never a pin the window leaves out: ⌘1 would go to a page with no
    /// place on screen (see Pinless.swift).
    private func countsForTabKeys(_ tab: Tab) -> Bool {
        !hides(tab) && prefs.tabKeyPins.includes(isPin: tab.pin != nil, shownAsRow: pinnedAsRow(tab))
    }

    private var numberedTabs: [(id: UUID, tab: Tab)] {
        let row = displayedTabs
        guard prefs.usesTabGroups else { return row.map { ($0.id, $0) } }
        let off = hiddenRowIDs
        let buckets = currentRow.groups
        // In an open group, a tab holding no page — put away, asleep, or not
        // opened since launch — is drawn dimmed as closed, so ⌘1–9 counts
        // past it, as ⌃Tab does (#1092): ⌘1 went to a group's closed tabs
        // before the open ones under them (#1159). The tab you're on still
        // counts. A folded group is one place while it holds a page, and
        // passed over like those tabs when none of its tabs does (#1186).
        let here = activeID
        let groups = tabGroups.flatMap { group -> [(id: UUID, tab: Tab)] in
            let members = (buckets[group.id] ?? []).filter { !off.contains($0.id) }
            guard group.collapsed else {
                return members.filter { !$0.asleep || $0.id == here }.map { ($0.id, $0) }
            }
            let current = active.flatMap { self.group(of: $0) == group.id ? $0 : nil }
            guard current != nil || members.contains(where: { !$0.asleep }),
                  let tab = current ?? members.max(by: { $0.touched < $1.touched }) else { return [] }
            return [(group.id, tab)]
        }
        return row.filter { $0.pin != nil }.map { ($0.id, $0) }
            + groups
            + (buckets[nil] ?? []).filter { !off.contains($0.id) }.map { ($0.id, $0) }
    }

    /// Which space each of ⌃1–⌃9 goes to, by the space's id, while its key
    /// is held, with Show tab numbers on and spaces on: the switch that
    /// numbers the tabs numbers the spaces' buttons too (idea 1451). In the
    /// order the keys count (switchSpace), every profile's in one window.
    /// A number moved to another key in Settings › Shortcuts isn't shown.
    var spaceShortcutNumbers: [UUID: Int] {
        guard prefs.showsTabShortcuts, prefs.usesSpaces, spaceKeysHeld else { return [:] }
        var numbers: [UUID: Int] = [:]
        for (index, space) in everySpace.prefix(9).enumerated() {
            let id = "spaces.\(index + 1)"
            guard let key = windowTools.shortcuts.key(for: id), key == windowTools.shortcuts.defaultKey(for: id) else { continue }
            numbers[space.id] = index + 1
        }
        return numbers
    }

    /// Only nine hints, worked out once for the window rather than by each tab.
    var tabShortcutNumbers: [UUID: Int] {
        guard prefs.showsTabShortcuts, commandHeld else { return [:] }
        let shown = tabShortcutTargets
        var numbers = Dictionary(uniqueKeysWithValues: shown.prefix(8).enumerated().map { ($0.element.id, $0.offset + 1) })
        if shown.count > 8, let last = shown.last { numbers[last.id] = 9 }
        return numbers
    }

    func clearTabSelection() {
        if !selectedTabIDs.isEmpty { selectedTabIDs.removeAll() }
        selectionAnchor = nil
    }

    /// Command toggles one tab; Shift picks the visible run from the last
    /// clicked tab (or the active tab when a selection begins). With the
    /// setting on, a pin clicked with ⌘ (and no ⇧) opens a new tab or moves
    /// a wandered tab instead.
    func extendTabSelection(to tab: Tab, modifiers: NSEvent.ModifierFlags) {
        if prefs.pinCommandOpensTab, tab.pin != nil, modifiers.contains(.command), !modifiers.contains(.shift) {
            commandClickPin(tab)
            return
        }
        let shown = selectableTabs.map(\.id)
        guard let end = shown.firstIndex(of: tab.id) else { return }
        if modifiers.contains(.shift) {
            let startID = selectionAnchor ?? activeID ?? tab.id
            let start = shown.firstIndex(of: startID) ?? end
            let range = Set(shown[min(start, end)...max(start, end)])
            selectedTabIDs = modifiers.contains(.command) ? selectedTabIDs.union(range) : range
            selectionAnchor = shown[start]
        } else if modifiers.contains(.command) {
            if selectedTabIDs.isEmpty, let active = activeID,
               shown.contains(active) {
                selectedTabIDs.insert(active)
            }
            if !selectedTabIDs.insert(tab.id).inserted { selectedTabIDs.remove(tab.id) }
            selectionAnchor = tab.id
        }
    }

    private var selectableTabs: [Tab] {
        shownTabs.flatMap { tab in
            split(for: tab).map { pair in pair.tabs.compactMap { id in tabs.first { $0.id == id } } } ?? [tab]
        }
    }

    var visibleSelectedTabCount: Int {
        selectableTabs.filter { selectedTabIDs.contains($0.id) }.count
    }

    var selectedTabLinkCount: Int {
        selectedTabLinks.count
    }

    var selectedTabLinks: [String] {
        selectableTabs.compactMap { tab in
            selectedTabIDs.contains(tab.id) ? tab.address?.absoluteString : nil
        }
    }

    func copySelectedTabLinks(to destination: NSPasteboard? = nil) {
        let links = selectedTabLinks
        guard !links.isEmpty else { return }
        let board = destination ?? pageServices.clipboard.board
        board.clearContents()
        board.setString(links.joined(separator: "\n"), forType: .string)
        announce(links.count == 1 ? "1 address copied" : "\(links.count) addresses copied")
    }

    /// ⌃Tab, ⌃⇧Tab: the next tab on screen, round to the first again. It
    /// walks the whole row from the tab you are on, so it finds its way out
    /// even when that tab is one the row doesn't show.
    /// Pins left out by the shortcut setting are passed over, even when
    /// starting from one of those pins.
    func step(_ direction: Int) {
        let shown = Set(shownTabs.filter(countsForTabKeys).map(\.id))
        guard let anchor = activeSplit?.left ?? activeID,
              shown.count > 1 || (shown.count == 1 && !shown.contains(anchor)),
              let here = tabs.firstIndex(where: { $0.id == anchor }) else { return }
        for n in 1..<tabs.count {
            let next = tabs[((here + direction * n) % tabs.count + tabs.count) % tabs.count]
            if shown.contains(next.id) { select(entry(next), taking: true); return }
        }
    }

    /// Where a key that picks a place in the row lands: a pair's page that
    /// had the keys last, not always its first.
    func entry(_ tab: Tab) -> Tab {
        guard let pair = split(for: tab), pair.left == tab.id, let id = pair.focused,
              let focused = tabs.first(where: { $0.id == id }) else { return tab }
        return focused
    }

    /// ⌘1–8: a tab or folded group in that place, without unfolding it.
    /// The number of the pin you're on takes you back to the tab you were
    /// on before it, unless Settings › Tabs › Advanced › ⌘1–9 always stay on
    /// the tab is on (#2604).
    func select(index: Int) {
        let targets = tabShortcutTargets
        guard targets.indices.contains(index) else { return }
        let tab = entry(targets[index].tab)
        if prefs.pinNumberGoesBack, !prefs.tabNumberStays, tab.pin != nil, activeID == tab.id, let back = tabBefore(tab) {
            select(back, taking: true)
            return
        }
        // The number of the tab you're on, its video full screen elsewhere:
        // the video front, as a click on its row (FullScreenReturn.swift).
        if tab.id == activeID, windows.fullScreenReturn.front(tab) { return }
        select(tab, unfoldGroup: false, taking: true)
    }

    /// The tab last left that is still in the row, other than `tab`.
    /// `awake`: never a pin put down, which closing a tab must not wake
    /// (see leave): ⌘W on a new tab went back to the pin put down before
    /// it, and ⌘W on that pin left a new tab again, for ever (#1656).
    func tabBefore(_ tab: Tab, awake: Bool = false) -> Tab? {
        let row = tabs.filter { standsInRow($0) && !hides($0) && !(awake && $0.pin != nil && $0.asleep) }
        guard let id = tabSwitcher.lastLeft(among: Set(row.map(\.id)), other: tab.id) else { return nil }
        return row.first { $0.id == id }
    }
}
