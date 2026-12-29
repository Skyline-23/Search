import Foundation

extension Browser {
    // MARK: - carried onto the pins, and off them

    /// Whether a tab carried onto the pins may become one there. Not a
    /// private tab (see pin). A page in Split View only when the whole
    /// split can go, pinned together: one half pinned would undo the pair
    /// under the hand.
    func pinsByDrag(_ tab: Tab) -> Bool {
        // Nowhere to let it go where its pins are left out.
        !hidesPins && tab.pin == nil && !tab.shy && (split(for: tab) == nil || pinnableSplit(tab) != nil)
            && tabs.contains { $0.id == tab.id }
    }

    /// The place a tab let go at `proposed` among the squares (or, with
    /// `listed`, the pinned rows) would really take: past the pins every
    /// space shows, which keep the head of the block (see keepBlocks) — and
    /// a shared pin among them — and never past the end.
    func pinSlot(_ tab: Tab, listed: Bool, proposed: Int) -> Int {
        let tier = tabs.filter { $0.pin != nil && $0.listed == listed && $0.id != tab.id }
        let shared = prefs.showsSharedPins ? tier.prefix(while: \.everywhere).count : 0
        let low = tab.everywhere ? 0 : shared
        let high = tab.everywhere ? shared : tier.count
        return min(max(proposed, low), high)
    }

    /// A tab carried onto the pins and let go there (Arc's drag): pinned as
    /// Pin Tab pins it — its page, its web view and its place in history
    /// kept — then put at `slot` among the squares, or with `listed` among
    /// the pinned rows. A pin of the other kind carried there changes kind,
    /// as Show as Row does. The pin is this space's own, as Pin Tab makes
    /// it; with pins in every space on, it lands after the shared ones.
    @discardableResult
    func pinDropped(_ tab: Tab, listed: Bool, at slot: Int) -> Bool {
        // Snapshot the carried selection before pinning changes tab.pin and
        // would leave the rest of the picked tabs out (#1395, idea 930).
        let batch = carried(with: tab)
        var pinned: [Tab] = []
        for item in batch {
            if item.pin == nil {
                guard pinsByDrag(item) else { continue }
                pin(item, listed: listed)
                guard item.pin != nil else { continue }
            } else if item.listed != listed {
                setListed(item, listed)
            }
            pinned.append(item)
        }
        guard !pinned.isEmpty else { return false }
        let lead = pinned.contains(where: { $0.id == tab.id }) ? tab : pinned[0]
        let at = pinSlot(lead, listed: listed, proposed: slot)
        // A split pinned whole lands as one, and a picked selection keeps its order.
        var movingIDs = Set<Tab.ID>()
        for item in pinned {
            if let pair = pinnedPair(of: item) {
                movingIDs.formUnion(pair.tabs)
            } else {
                movingIDs.insert(item.id)
            }
        }
        let moving = tabs.filter { movingIDs.contains($0.id) }
        let carried = Set(moving.map(\.id))
        let pins = tabs.filter { $0.pin != nil }
        var tier = pins.filter { $0.listed == listed && !carried.contains($0.id) }
        tier.insert(contentsOf: moving, at: min(at, tier.count))
        let squares = listed ? pins.filter { !$0.listed } : tier
        let rows = listed ? tier : pins.filter(\.listed)
        let row = squares + rows + tabs.filter { $0.pin == nil }
        if !row.elementsEqual(tabs, by: { $0.id == $1.id }) { tabs = row }
        writeSession(now: true)
        return true
    }

    /// A pin carried out among the tabs and let go there: unpinned as Unpin
    /// unpins it — a pin every space shows leaves them all, as it does from
    /// the menu — and put at `slot` among the tabs in no group, or into
    /// `group`. The page stays as it is.
    @discardableResult
    func unpinDropped(_ tab: Tab, at slot: Int, group: UUID? = nil) -> Bool {
        guard tab.pin != nil, tabs.contains(where: { $0.id == tab.id }) else { return false }
        // A split pinned whole comes out whole, still a split: the last page
        // first, as each goes to the head of the tabs.
        let together = pinnedPair(of: tab).map { pair in pair.tabs.compactMap { id in tabs.first { $0.id == id } } }
        if let together {
            for member in together.reversed() { unpin(member, keepingSplit: true) }
        } else {
            unpin(tab)
        }
        let lead = together?.first ?? tab
        if let group, prefs.usesTabGroups, tabGroups.contains(where: { $0.id == group }) {
            move(lead, toGroup: group)
        } else if prefs.usesTabGroups {
            let peers = tabs(in: nil).filter(standsInRow)
            move(lead, within: nil, to: min(max(0, slot), peers.count - 1))
        } else {
            moveDisplayedTab(lead, to: min(pinnedCount + max(0, slot), displayedTabs.count - 1))
        }
        writeSession(now: true)
        return true
    }
}
