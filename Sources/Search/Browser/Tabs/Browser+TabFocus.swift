import Foundation
import TabPolicy

extension Browser {
    /// Apply only window effects here. TabFocusChange decides what is a
    /// departure and TabRecency owns the order, without holding pages.
    func focusChanged(from oldValue: Tab.ID?) {
        typing.query.cancel()
        typing.tabQuery.cancel()
        let previous = visibleTab(oldValue)
        let next = visibleTab(activeID)
        if prefs.usesTabGroups, tabGroups.contains(where: { group in
            group.collapsed && (previous?.groupID == group.id || next?.groupID == group.id)
        }) { foldedPicks += 1 }
        leavePrivateWords()
        previous?.built?.clearMessageCodeHint()
        let destination = activeSplit?.left ?? activeID
        if let destination { tabJumps.visit(destination) }
        // A Meet call left gets Meet's own little window, as in Chrome;
        // the one come back to loses it (see MeetPiP.swift).
        MeetPiP.switched(from: previous, to: next)
        // A tab with a peek waiting on it comes back with it; the one in
        // front over another tab waits on its own (see Peek.swift).
        if let id = activeID, !parkedPeeks.isEmpty { switchPeeks(to: id) }
        followPeek()
        // Going to another tab ends a page's run of links (see
        // placeForLink) — but with links opened in front beside their
        // page, not going between the page and the tabs it opened: each
        // of them is in front as it opens, and you go back to the page
        // for the next.
        if !(frontLinksBeside && linkRun.map({ run in
            [oldValue, activeID].allSatisfy { $0 == run.opener || $0.map(run.opened.contains) == true }
        }) == true) {
            linkRun = nil
        }
        if veiling { stopHiding() }
        if snapping { stopSnapping() }
        if styling != nil { styling = nil }
        if prompts.displayTab?.id == oldValue { cancelDisplay() }
        if prompts.decideTab?.id == oldValue { settleCapture() }
        clearTabSelection()
        // What was found belongs to the page just left; the words typed
        // go on to be looked for on this one.
        invalidateFindPage(retryOnActiveTab: true)
        guard let old = oldValue else { return }
        linkStatus.dismiss()
        // Sleep starts counting from the last moment this page was on screen.
        let left = visibleTab(old)
        left?.touch()
        // Let the caller finish using its tab indexes before removing
        // the field. A draft, a split or a page now owns a real tab.
        if let left, left.isFloatingPlaceholder, activeID != nil, typed.isEmpty {
            DispatchQueue.main.async { [weak self, weak left] in
                guard let self, let left, left.isFloatingPlaceholder,
                      let active, active !== left, !splits.contains(where: { $0.contains(left.id) })
                else { return }
                close(left)
            }
        }
        // Settling a prompt can run client code. Read the current splits
        // after those callbacks before applying any focus index.
        let move = TabFocusChange(from: old, to: activeID, splits: prefs.splitView ? splits : [])
        for id in move.otherPanes { visibleTab(id)?.touch() }
        if let index = move.focusIndex { splits[index].focused = activeID }
        guard !move.staysInSplit else { return }
        tabSwitcher.cancel()
        if let departed = visibleTab(move.departure) {
            tabSwitcher.left(departed, directory: tabDirectory, current: move.destination)
        }
    }
}

extension Browser {
    var tabDirectory: TabDirectory {
        if let cachedDirectory { return cachedDirectory }
        let directory = TabDirectory(row: tabs.lazy.map(\.id), parked: parked.values.lazy.flatMap { $0.tabs.lazy.map(\.id) })
        cachedDirectory = directory
        return directory
    }

    func visibleTab(_ id: Tab.ID?) -> Tab? {
        guard let id, let offset = tabDirectory.position(of: id) else { return nil }
        return tabs[offset]
    }
}
