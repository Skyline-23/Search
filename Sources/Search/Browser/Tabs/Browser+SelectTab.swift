import SwiftUI

extension Browser {
    func select(_ tab: Tab, floatPrevious: Bool = true, unfoldGroup: Bool = true, taking: Bool = false) {
        // Picked, `taking`, its page awake in another window, with Move the
        // page to the window you're using on: that page comes here, and is
        // the one picked. Only a pick (its row, the keys, Bring here, Move to
        // Window), not a tab landed on: the neighbour of one closed, one
        // restored, another window's row changing. Two windows landing on
        // the same tab would take its page from each other, and a page
        // would go to a window you aren't using.
        if taking, let live = takeLivePage(for: tab) {
            return select(live, floatPrevious: floatPrevious, unfoldGroup: unfoldGroup)
        }
        // Picked again here, its page gone to another window that has let
        // it sleep since: woken here, as any sleeping tab picked is.
        if taking, tab.away, tab.id == activeID {
            catchUp(tab)
            if !tab.wake() { tab.revive() }
            return
        }
        // Paused from the player and gone to: the pause is the page's now,
        // to play from its own button (Player.swift).
        if tab.stilled { tab.handPause() }
        if let pair = split(for: tab), activeSplit?.id == pair.id, activeID != tab.id {
            focusPane(tab)
            return
        }
        // A folded group opens for the tab you go to in it. With groups off,
        // they are kept as they were and nothing about them is saved.
        if unfoldGroup, prefs.usesTabGroups, let id = tab.groupID,
           let index = tabGroups.firstIndex(where: { $0.id == id }), tabGroups[index].collapsed {
            tabGroups[index].collapsed = false
            foldedPicks += 1
            writeSession(now: true)
        }
        // A peek is over the tab it was opened from; another tab puts it
        // away, or, with Peek stays with its tab on, hides it until that tab
        // is back (see peekInFront). Not one over the tab picked, come with
        // its page from another window (Twins.takeLivePage).
        if peekTab != nil, tab.id != activeID, peekFrom != tab.id, !prefs.peekStays { closePeek() }
        // Before ⌘K is put away below: its words were for finding a tab, not
        // a draft for the blank one it was pressed on.
        if tab.id != activeID, !summoning, let here = active, here.isBlank { here.draft = typed }
        // Only what is set is put away: each of these tells the whole window.
        if editingTab != nil { cancelTabEdit() }
        if summoning { summoning = false }
        if suggesting != nil { suggesting = nil }
        // Back on a tab with the caret still in a box, the list may come again.
        credentials.looked = nil
        guard tab.id != activeID else { return }
        // The AI panel is about the page it was opened on.
        if assisting != nil { closeAssistant() }
        // An extension's panel opened for one tab goes and comes with it.
        sidePanelFollows(tab)
        // Coming back to the tab whose video is out brings it home first, so
        // it is never lifted and landed in the same breath.
        if floating == tab.id { land() }
        // Not one scrolled past: back in the page, it would play out of sight.
        if pictured == tab.id, !playback.scrolledOut { unpicture(tab) }
        if floatPrevious { leaving() }
        // Landed on, not picked, its page awake in another window: it stays
        // there, and this tab says so (Twins.showsAway).
        let away = !taking && showsAway(tab)
        // Asleep here and read in another window since: it wakes where that
        // window is (see Twins.swift).
        if !away { catchUp(tab) }
        activeID = tab.id
        tab.touch()
        // A tab brought back from last time, or waking from ⌘W while pinned,
        // opens the moment you look at it — and only if there was nothing to
        // wake is this the other case, one whose page quietly died while you
        // were elsewhere, which revive() checks for on its own.
        if !away, !tab.wake() { tab.revive() }
        // Show the page now rather than after SwiftUI's update (see PaneStage.show(now:)).
        if activeSplit == nil, let window { PaneStage.stages.object(forKey: window)?.show(now: tab) }
        if let pair = activeSplit {
            for other in tabs where pair.contains(other.id) && other.id != tab.id {
                if !other.isBlank, !showsAway(other), !other.wake() { other.revive() }
            }
        }
        rememberSession()
        editing = false
        typed = tab.isBlank ? tab.draft : ""
        if tab.isBlank { focusRequest += 1 }
    }

    /// Leave the old field's mode behind. A blank tab shows its own
    /// field without raising ⌘L, ⌘K or the floating ⌘T field.
    func resetAddressField() {
        summoning = false
        cycling = false
        editing = false
        typed = ""
    }
}
