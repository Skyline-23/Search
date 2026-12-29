import Foundation

extension Browser {
    /// The page links were last opened behind from, and the last of them:
    /// the next one from that page goes after it (see placeForLink).
    struct LinkRun {
        let opener: Tab.ID
        let last: Tab.ID
        /// Every tab of the run, for going between them and the page
        /// without ending it (see frontLinksBeside).
        var opened: Set<Tab.ID> = []
    }

    func replaceSplitMember(_ old: Tab.ID, with new: Tab.ID) {
        guard let index = splits.firstIndex(where: { $0.contains(old) }) else { return }
        splits[index].replace(old, with: new)
    }

    /// Where a new tab goes: beside the tab you are on — but never among the
    /// pins, which a new tab isn't one of: from a pin, it comes first after
    /// them. A link from another app, with a pin in front, landed between two
    /// (#219).
    func placeForNew() -> Int {
        if prefs.newTabPlace == .top { return pinnedCount }
        if prefs.newTabPlace == .end { return tabs.count }
        guard let here = tabs.firstIndex(where: { $0.id == activeID }) else { return tabs.count }
        let after = activeSplit.flatMap { pair in tabs.firstIndex { $0.id == pair.right } } ?? here
        return max(after + 1, pinnedCount)
    }

    /// Where ⌘T's tab goes, a private one, and a page a link opens in front
    /// of you: the end of the row, as always, unless the top was chosen.
    /// After current is for links opened from the tab you are on.
    func placeForFront() -> Int {
        prefs.newTabPlace == .top ? pinnedCount : tabs.count
    }

    /// Where ⌘T's tab goes, a private one and the empty one it goes back
    /// to. With Settings › Tabs › ⌘T opens after current too, where a link
    /// opened behind goes: right after the tab you're on — after its split,
    /// after the pins from a pin. ⌘T's tab is in no group, so from a grouped
    /// tab it goes where it always did. Off unless asked for: the end.
    func placeForNewTab() -> Int {
        guard prefs.newTabAfterCurrent, prefs.newTabPlace == .next,
              !(prefs.usesTabGroups && active.flatMap(group(of:)) != nil) else { return placeForFront() }
        return placeForNew()
    }

    /// Where a link opened behind its page goes — ⌘-click, the middle button,
    /// Open Link in New Tab — with After current: right after that page, and
    /// after the links it already opened, so a row of them reads in the order
    /// they were clicked, as in Safari, Chrome and Arc. Each went straight
    /// after the page, the last clicked first. The run ends when you go to
    /// another tab or the page goes somewhere else. Whatever the new tab
    /// position: Top and Bottom (#621) are for ⌘T and pages opened in front,
    /// and with Top a ⌘-click went to the top too, away from the page it
    /// came from — Arc keeps new tabs on top and links under their page.
    /// In a group, the run stays in it; a pair is one place.
    func placeForLink(from source: Tab?) -> Int {
        guard let source = source.flatMap({ source in tabs.first { $0.id == source.id } }) ?? active,
              let here = tabs.firstIndex(where: { $0.id == source.id }) else { return placeForNew() }
        var anchor = here
        // With links opened in front beside their page, the last of the run
        // still in the row: one of them closed on the way back to the page
        // shouldn't send the next one in front of the others.
        let lastOfRun = linkRun.flatMap { run in
            frontLinksBeside ? tabs.lastIndex { run.opened.contains($0.id) } : tabs.firstIndex { $0.id == run.last }
        }
        if let run = linkRun, run.opener == source.id,
           let last = lastOfRun, last > here,
           tabs[last].groupID == source.groupID {
            anchor = last
        }
        let after = split(for: tabs[anchor]).flatMap { pair in tabs.firstIndex { $0.id == pair.right } } ?? anchor
        return max(after + 1, pinnedCount)
    }

    /// A link just opened behind `source`: the next one goes after it.
    func noteLink(_ tab: Tab, from source: Tab?) {
        // Every link opened behind passes here — ⌘-click, the middle button,
        // Open Link in New Tab — so ⌃Tab finds it here too. One opened in
        // front is on screen, and takes its place when it is left.
        tabSwitcher.openedBehind(tab.id)
        openedBehindLast = tab.id
        guard let source, tabs.contains(where: { $0.id == source.id }) else { return }
        let earlier = linkRun.flatMap { $0.opener == source.id ? $0.opened : nil } ?? []
        linkRun = LinkRun(opener: source.id, last: tab.id, opened: earlier.union([tab.id]))
    }

    /// Settings › Tabs › Links opened in front go beside their page, which
    /// counts only with After current: Top and Bottom are for pages opened
    /// in front (see placeForLink).
    var frontLinksBeside: Bool { prefs.frontLinksBeside && prefs.newTabPlace == .next }

    func placeBlank(_ tab: Tab) {
        guard let from = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let to = placeForNewTab()
        // Moving an existing tab removes its old slot before inserting it.
        move(tab, to: from < to ? to - 1 : to)
    }

    /// A tab made outside the row — a peek being kept — put in it at `index`.
    func insert(_ tab: Tab, at index: Int) {
        tabs.insert(tab, at: safeInsertionIndex(index))
        rememberSession()
    }

    func safeInsertionIndex(_ proposed: Int) -> Int {
        let index = min(max(0, proposed), tabs.count)
        guard index < tabs.count, let pair = split(for: tabs[index]), pair.left != tabs[index].id else { return index }
        // Inside a split: after its last page.
        return (tabs.firstIndex { $0.id == pair.right }).map { $0 + 1 } ?? index + 1
    }

    func adopt(_ tab: Tab) {
        prepare(tab)
        tabs.append(tab)
        if activeID == nil { activeID = tab.id }
    }
}
