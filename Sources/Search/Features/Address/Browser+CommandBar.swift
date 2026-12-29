import AppKit

extension Browser {
    // MARK: - guessing

    /// ⌘K again, with ⌘ still down: one step further down the list.
    func stepSummon() {
        cycling = true
        walk(1)
    }

    /// ⌘ let go of: take whatever the walk landed on.
    func landSummon() {
        typing.summonHeld = false
        guard cycling else { return }
        cycling = false
        guard picked != nil else { return }
        submit()
    }

    /// ⌘K. Only what is open, nothing else.
    func summon() {
        let words = wordsToCarry ?? ""
        reviewing = false
        cancelTabEdit()
        launching = false
        inlineEdit = false
        summoning = true
        // Search Tabs… clicked in the menu raises it with ⌘ up, and no
        // release would come to say so: the next ⌘K walked the list.
        typing.summonHeld = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        typed = words
        editing = true
        focusRequest += 1
    }

    /// ⌘K pressed, by its key or its menu item. With ⌘ still down from the
    /// press that raised the switcher, a step down its list, as ⌘Tab walks;
    /// pressed afresh while it is up, it is put away, as ⌘T and ⌘L put theirs.
    /// It used to walk on a fresh press too, so ⌘K, let go, ⌘K switched to
    /// the second page in the list with no list left to say so.
    func searchTabsKey() {
        if summoning, editing, typing.summonHeld, !offers.isEmpty {
            stepSummon()
        } else if summoning, editing {
            // Back to the blank tab's own field, or the page as it was.
            if active?.isBlank == false { putAway() } else { dismiss() }
        } else {
            summon()
        }
    }
}
