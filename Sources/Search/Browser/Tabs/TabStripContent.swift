import AppKit
import TabPolicy

/// A value for one pass through the strip. Drawing, fitting and scrolling
/// all see the same folded groups, split representatives and hidden pins.
/// Only the membership index is long-lived. A focus change, a split move
/// or a window resize gets fresh dimensions on the next pass.
@MainActor
struct TabStripContent {
    struct Section: Identifiable {
        let group: TabGroup
        let members: [Tab]
        let spaced: Bool
        var id: UUID { group.id }
    }

    let sections: [Section]?
    let pins: [Tab]
    /// With groups off this is the whole row, in its original order.
    let run: [Tab]
    let divider: Bool
    let sizing: StripSizing
    private let splitCounts: [Tab.ID: Int]

    init(browser: Browser, gap: CGFloat) {
        let prefs = browser.prefs
        let splits = prefs.splitView ? browser.splits : []
        if prefs.usesTabGroups {
            let index = browser.currentRow
            let paired = browser.pairedOff
            let hidden = browser.hiddenRowIDs(including: paired)
            func visible(_ tabs: [Tab]) -> [Tab] {
                hidden.isEmpty ? tabs : tabs.filter { !hidden.contains($0.id) }
            }
            let loose = visible(index.groups[nil] ?? [])
            let groups = browser.tabGroups
            let spaced = GroupBand.spaced(groups, looseAfter: !loose.isEmpty)
            let numbers = prefs.showsTabShortcuts
            var width = CGFloat(spaced.count) * (GroupBand.Air.space + gap - Metrics.tabGap)
            let sections = groups.map { group in
                width += browser.tabText.heading(group.name, numbered: numbers && group.collapsed)
                let members = browser.visible(group, among: index.groups[group.id] ?? [], off: paired)
                return Section(group: group, members: members, spaced: spaced.contains(group.id))
            }
            self.init(run: loose, pins: browser.hidesPins ? [] : visible(index.pins),
                      sections: sections, headings: width, splits: splits, gap: gap)
        } else {
            self.init(run: browser.drawnTabs, splits: splits, gap: gap)
        }
    }

    init(run: [Tab], pins: [Tab] = [], sections: [Section]? = nil,
         headings: CGFloat = 0, splits: [TabSplit], gap: CGFloat) {
        self.run = run
        self.pins = pins
        self.sections = sections
        let pinned = sections == nil ? run.reduce(0) { $0 + ($1.pin == nil ? 0 : 1) } : pins.count
        let count = (sections?.reduce(run.count) { $0 + $1.members.count } ?? (run.count - pinned))
        let headingsCount = sections?.count ?? 0
        divider = pinned > 0 && count + headingsCount > 0
        let gaps = max(0, pinned + count + headingsCount - 1)
        let fixed = CGFloat(pinned) * Metrics.pinWidth + CGFloat(gaps) * gap + headings
            + (divider ? PinLine.width + gap : 0)

        // Empty on an ordinary row. Only visible non-pin representatives
        // contribute extra width. Drag steps use the same lookup for every group.
        var pairs: [Tab.ID: Int] = [:]
        var pages: [Int] = []
        if !splits.isEmpty {
            for split in splits where split.left != split.right && pairs[split.left] == nil {
                pairs[split.left] = split.tabs.count
            }
            func include(_ tabs: [Tab]) {
                for tab in tabs where tab.pin == nil {
                    if let count = pairs[tab.id] { pages.append(count) }
                }
            }
            include(run)
            if let sections { for section in sections { include(section.members) } }
        }
        splitCounts = pairs
        sizing = StripSizing(fixed: fixed, flexibleCount: count, splits: pages)
    }

    func steps(_ tabs: [Tab], each: CGFloat) -> [CGFloat] {
        tabs.map { tab in
            if tab.pin != nil { return Metrics.pinWidth + Metrics.tabGap }
            let width = splitCounts[tab.id].map { StripSizing.splitWidth(base: each, pages: $0) }
            return (width ?? each) + Metrics.tabGap
        }
    }

    func fit(in room: CGFloat) -> CGFloat {
        sizing.fit(in: room, within: Metrics.tabMinWidth...Metrics.tabWidth)
    }
}
