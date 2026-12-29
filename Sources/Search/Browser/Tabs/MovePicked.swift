import Foundation

// Several tabs picked in the column (⌘- or ⇧-click, see
// Browser.extendTabSelection) go into a pin folder or a tab group together,
// by a drag or by the tab menu, in the order the column shows them (idea
// 1092). One move of them is one step back: with Settings › Tabs › ⌘Z
// reopens a closed tab on, ⌘Z right after the move puts every one of them
// back where it was, folders and groups as they were, as it does a close.
// A split made of two tabs, or one more page added to it, is one step back
// the same way (TabUndo.Kind.split).

extension Browser {
    /// `change`, kept as one step for ⌘Z when it moved anything. A move
    /// made inside another is part of that one.
    func undoableMove(_ kind: TabUndo.Kind = .move, _ change: () -> Void) {
        windows.undo.move(in: self, kind: kind, change: change)
    }

    var canUndoMove: Bool { windows.undo.moveToUndo(in: self) != nil }

    /// ⌘Z, just after a move or a split: every tab it moved back where it
    /// was, and the splits as they were.
    func undoMove() {
        guard let last = windows.undo.moveToUndo(in: self) else { return }
        windows.undo.clear()
        objectWillChange.send()
        last.before.restore(in: self, restoringSplit: last.kind == .split)
        arrangePinFolders()
        writeSession(now: true)
        switch last.kind {
        case .split: announce("Split undone")
        case .resize: announce("Size undone")
        case .move: announce("Move undone")
        }
    }

    /// Pinned rows into a folder (nil: the top) together, in the order the
    /// row has them: beside `anchor`, or at the end of that folder's pins.
    /// Those that can't go in a folder stay where they are.
    func movePins(_ pins: [Tab], into folder: UUID?, anchor: Tab.ID? = nil, after: Bool = false) {
        let ids = Set(pins.map(\.id))
        let moving = tabs.filter { ids.contains($0.id) && takesFolder($0) }
        guard !moving.isEmpty else { return }
        undoableMove {
            // Never into a live folder: what it holds is its feed's.
            let folder = folder.flatMap { id in pinFolders.contains { $0.id == id && !$0.isLive } ? id : nil }
            objectWillChange.send()
            let folders = pinFolders
            if !folders.isEmpty {
                var kept = PinTree.leaving(Set(moving.compactMap(\.pinID)), in: windows.pins.defs(spaceID), folders: folders)
                // Immediately after the target, ahead of any folders there.
                if after, let anchor, !ids.contains(anchor),
                   let key = tabs.first(where: { $0.id == anchor })?.pinID {
                    for i in kept.indices where kept[i].parent == folder && kept[i].afterPin == key {
                        kept[i].afterPin = moving.last?.pinID
                    }
                }
                if kept != folders { savePinFolders(kept) }
            }
            for tab in moving { tab.pinFolder = folder }
            let carried = Set(moving.map(\.id))
            var row = tabs.filter { !carried.contains($0.id) }
            if let anchor, let at = row.firstIndex(where: { $0.id == anchor }) {
                row.insert(contentsOf: moving, at: after ? at + 1 : at)
            } else {
                let end = (row.lastIndex { $0.pin != nil && $0.listed && !$0.shy }).map { $0 + 1 }
                    ?? row.firstIndex { $0.pin == nil || $0.shy } ?? row.count
                row.insert(contentsOf: moving, at: end)
            }
            rearrangeTabs(row)
            arrangePinFolders()
            writeSession(now: true)
        }
        // Done with them: the move was what they were picked for.
        clearTabSelection()
    }

    /// Whether `tab` can be filed in a pin folder — already a pinned row of
    /// this space, or an unpinned web tab that can be pinned as a row on the
    /// way in (#1395, #1402, idea 930).
    func canEnterFolder(_ tab: Tab) -> Bool {
        takesFolder(tab) || (tab.pin == nil && tab.isWeb && !tab.shy && split(for: tab) == nil)
    }

    /// Files picked tabs into a pin folder together, pinning any unpinned web
    /// tabs as rows first so they land in the folder in their column order
    /// (#1395, idea 930).
    func putInFolder(_ several: [Tab], into folder: UUID?) {
        let eligible = several.filter { canEnterFolder($0) }
        guard !eligible.isEmpty else { return }
        for tab in eligible where tab.pin == nil { pin(tab, listed: true) }
        movePins(eligible, into: folder)
    }

    /// Makes a new pin folder holding several picked tabs at once, pinning any
    /// unpinned web tabs as rows first (#1402, idea 930).
    @discardableResult
    func newPinFolder(named name: String = "New Folder", holding several: [Tab], rename: Bool = true) -> UUID? {
        let eligible = several.filter { canEnterFolder($0) }
        guard let first = eligible.first else { return nil }
        let allPinned = eligible.allSatisfy { $0.pin != nil }
        for tab in eligible where tab.pin == nil { pin(tab, listed: true) }
        var made: UUID?
        let work = {
            if let id = self.newPinFolder(named: name, holding: first, rename: rename) {
                made = id
                self.movePins(eligible, into: id)
            }
        }
        if allPinned { undoableMove(.move, work) } else { work() }
        return made
    }

    /// Tabs into a group (nil: out of their groups) together, as the tab
    /// menu's Move to Group does: each keeps its place among the others.
    func move(_ several: [Tab], toGroup id: UUID?) {
        undoableMove {
            for tab in several { move(tab, toGroup: id) }
        }
        clearTabSelection()
    }

    /// The tab menu's Move to Group › New Group: a group holding these, in
    /// their order, named for its editing.
    @discardableResult
    func addTabGroup(containing several: [Tab]) -> UUID? {
        guard let first = several.first else { return nil }
        var made: UUID?
        undoableMove {
            let id = addTabGroup(containing: first)
            made = id
            for tab in several.dropFirst() { move(tab, toGroup: id) }
        }
        clearTabSelection()
        return made
    }
}
