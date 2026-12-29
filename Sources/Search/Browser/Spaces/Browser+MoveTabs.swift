import Combine
import Foundation

extension Browser {
    enum MoveArrival {
        case followActive
        case stay
        case show
    }

    /// Dragged from one place in the row to another.
    func move(_ tab: Tab, to index: Int) {
        guard tabs.indices.contains(index) else { return }
        let target = tabs[index]
        let representative = split(for: target)?.left ?? target.id
        guard let destination = displayedTabs.firstIndex(where: { $0.id == representative }) else { return }
        moveDisplayedTab(tab, to: destination)
    }

    /// Put a tab in another space. If its store changes, ask only when the
    /// page has unsaved form entries; the new view then opens in that space.
    /// The page in front, moved on its own, takes the window with it so it
    /// stays on screen in its new space; a background tab, or one carried
    /// between the panels (SpacesSpread.swift, `.stay`), goes quietly.
    func move(_ tab: Tab, toSpace id: UUID, arrival: MoveArrival = .followActive, then: (() -> Void)? = nil) {
        guard prefs.usesSpaces, id != spaceID,
              spaces.contains(where: { $0.id == id }),
              tabs.contains(where: { $0.id == tab.id }), !tab.bench,
              tab.address.flatMap({ Browser.extensionHost(of: $0) }) == nil
        else { return }

        let complete: () -> Void = { [weak self, weak tab] in
            guard let self, let tab else { return }
            // A page of a split stays behind with its partner, as it always
            // has; one on its own is still the page on screen after the move.
            let front = arrival != .stay && self.activeID == tab.id && self.split(for: tab) == nil
            guard self.finishMove(tab, toSpace: id, front: front) else { return }
            if front || arrival == .show { self.switchSpace(to: id) }
            then?()
        }
        guard !tab.shy, tab.store !== directory.store(for: id) else {
            complete()
            return
        }
        let from = spaceID
        pageReads.observe(tab.unsaved()) { answer in
            answer.sink { [weak self, weak tab] unsaved in
                guard let self, let tab, self.spaceID == from,
                      self.tabs.contains(where: { $0.id == tab.id }),
                      let destination = self.spaces.first(where: { $0.id == id })
                else { return }
                if unsaved {
                    let questions = self.windows.questions
                    let choice = questions.sure(
                        "Move Tab?",
                        detail: "This page has unsaved form entries. It will reopen in “\(destination.name)” with that Space’s sign-ins, so the entries may be lost.",
                        confirm: "Move"
                    )
                    questions.replies.observe(choice) { $0.sink(receiveValue: complete) }
                } else {
                    complete()
                }
            }
        }
    }

    /// Group menu › Move Group to Space: every tab of a group, in its order,
    /// into another space, where it is the same group — its name, folded or
    /// not — after that space's own groups. As Move to Space for one tab: a
    /// space with other sign-ins asks first only when a page has unsaved
    /// form entries, once for the group.
    func move(group id: UUID, toSpace target: UUID) {
        guard prefs.usesSpaces, target != spaceID,
              let destination = spaces.first(where: { $0.id == target }),
              let group = tabGroups.first(where: { $0.id == id })
        else { return }
        let members = tabs.filter { $0.groupID == id && $0.pin == nil && !$0.bench
            && $0.address.flatMap({ Browser.extensionHost(of: $0) }) == nil }
        guard !members.isEmpty else { return }
        let from = spaceID
        let complete: () -> Void = { [weak self] in
            guard let self, self.spaceID == from else { return }
            self.finishGroupMove(group, members.filter { tab in self.tabs.contains { $0.id == tab.id } }, to: destination)
        }
        let store = directory.store(for: target)
        let checking = members.filter { !$0.shy && $0.store !== store }
        guard !checking.isEmpty else { return complete() }
        pageReads.observe(PageDrafts.any(in: checking).receive(on: DispatchQueue.main)) { answer in
            answer.sink { unsaved in
                guard unsaved else { return complete() }
                let questions = self.windows.questions
                let choice = questions.sure(
                    "Move Group?",
                    detail: "A page in this group has unsaved form entries. The group will reopen in “\(destination.name)” with that Space’s sign-ins, so the entries may be lost.",
                    confirm: "Move"
                )
                questions.replies.observe(choice) { $0.sink(receiveValue: complete) }
            }
        }
    }

    private func finishGroupMove(_ group: TabGroup, _ members: [Tab], to destination: Space) {
        guard !members.isEmpty else { return }
        // The tab on screen goes with the group: the one after the group
        // comes to the front instead, or the one before it, not each of the
        // group's tabs in turn on the way out.
        if let activeID, members.contains(where: { $0.id == activeID }) {
            let ids = Set(members.map(\.id))
            let at = tabs.firstIndex { $0.id == activeID } ?? 0
            let after = tabs[at...].first { !ids.contains($0.id) && standsInRow($0) }
            let before = tabs[..<at].last { !ids.contains($0.id) && standsInRow($0) }
            if let next = after ?? before { select(next, floatPrevious: false) }
        }
        for tab in members { finishMove(tab, toSpace: destination.id, group: group, quietly: true) }
        writeSession(now: true)
        if let row = parked[destination.id] { writeSession(now: true, space: destination.id, row: row) }
        announce("Moved \(group.name) to \(destination.name)")
    }

    /// Folder menu › Move Folder to Space: a pinned-rows folder, the folders
    /// inside it and the pins in them, into another space, where they are the
    /// same folders — names, nesting, fold — at the top after its own, the
    /// pins in their order. Pins that can't go stay here at the top of the
    /// rows, as Delete Folder leaves them. As Move Group to Space, a space
    /// with other sign-ins asks first only when a page has unsaved form
    /// entries, once for the folder.
    func move(pinFolder id: UUID, toSpace target: UUID, show: Bool = false) {
        guard prefs.usesSpaces, prefs.showsPinFolders, !privateWindow, target != spaceID,
              let destination = spaces.first(where: { $0.id == target }),
              let folder = pinFolders.first(where: { $0.id == id })
        else { return }
        let subtree = pinFolderSubtree(id)
        let members = tabs.filter { $0.pin != nil && $0.pinFolder.map(subtree.contains) == true }
        let movable = members.filter { takesFolder($0) && !$0.bench
            && $0.address.flatMap({ Browser.extensionHost(of: $0) }) == nil }
        let from = spaceID
        let complete: () -> Void = { [weak self] in
            guard let self, self.spaceID == from else { return }
            // The folders first, so the pins arriving find theirs there.
            let carried = PinTree.carrying(id, from: self.pinFolders, onto: windows.pins.folders(target))
            windows.pins.setFolders(target, carried.there, from: self)
            let going = movable.filter { tab in self.tabs.contains { $0.id == tab.id } }
            // The tab on screen goes with them: the nearest one staying comes
            // to the front, not each of the pins in turn on the way out.
            if let activeID = self.activeID, going.contains(where: { $0.id == activeID }) {
                let ids = Set(going.map(\.id))
                let at = self.tabs.firstIndex { $0.id == activeID } ?? 0
                let after = self.tabs[at...].first { !ids.contains($0.id) && self.standsInRow($0) }
                let before = self.tabs[..<at].last { !ids.contains($0.id) && self.standsInRow($0) }
                if let next = after ?? before { self.select(next, floatPrevious: false) }
            }
            for tab in going { self.finishMove(tab, toSpace: target, quietly: true, keepingFolder: true) }
            for tab in members where !going.contains(where: { $0.id == tab.id }) { tab.pinFolder = nil }
            if let editing = self.editingPinFolder, subtree.contains(editing) { self.editingPinFolder = nil }
            self.objectWillChange.send()
            windows.pins.setFolders(self.spaceID, carried.left, from: self)
            self.arrangePinFolders()
            self.writeSession(now: true)
            if let row = self.parked[target] { self.writeSession(now: true, space: target, row: row) }
            self.announce("Moved \(folder.name) to \(destination.name)")
            if show { self.switchSpace(to: target) }
        }
        let store = directory.store(for: target)
        let checking = movable.filter { !$0.shy && $0.store !== store }
        guard !checking.isEmpty else { return complete() }
        pageReads.observe(PageDrafts.any(in: checking).receive(on: DispatchQueue.main)) { answer in
            answer.sink { unsaved in
                guard unsaved else { return complete() }
                let questions = self.windows.questions
                let choice = questions.sure(
                    "Move Folder?",
                    detail: "A page in this folder has unsaved form entries. The folder will reopen in “\(destination.name)” with that Space’s sign-ins, so the entries may be lost.",
                    confirm: "Move"
                )
                questions.replies.observe(choice) { $0.sink(receiveValue: complete) }
            }
        }
    }

    /// Move to Space with several tabs picked: each goes as Move to Space
    /// takes one, and a space with other sign-ins asks first only when a
    /// page has unsaved form entries, once for all of them.
    func move(_ moving: [Tab], toSpace id: UUID, show: Bool = false) {
        guard prefs.usesSpaces, id != spaceID,
              let destination = spaces.first(where: { $0.id == id })
        else { return }
        let members = moving.filter { tab in
            tabs.contains { $0.id == tab.id } && !tab.bench && !tab.everywhere
                && tab.address.flatMap({ Browser.extensionHost(of: $0) }) == nil
        }
        guard !members.isEmpty else { return }
        let from = spaceID
        let complete: () -> Void = { [weak self] in
            guard let self, self.spaceID == from else { return }
            let going = members.filter { tab in self.tabs.contains { $0.id == tab.id } }
            guard !going.isEmpty else { return }
            // The tab on screen goes too: the nearest one staying comes to
            // the front, not each of the moving tabs in turn on the way out.
            if let activeID = self.activeID, going.contains(where: { $0.id == activeID }) {
                let ids = Set(going.map(\.id))
                let at = self.tabs.firstIndex { $0.id == activeID } ?? 0
                let after = self.tabs[at...].first { !ids.contains($0.id) && self.standsInRow($0) }
                let before = self.tabs[..<at].last { !ids.contains($0.id) && self.standsInRow($0) }
                if let next = after ?? before { self.select(next, floatPrevious: false) }
            }
            for tab in going { self.finishMove(tab, toSpace: id, quietly: true) }
            self.writeSession(now: true)
            if let row = self.parked[id] { self.writeSession(now: true, space: id, row: row) }
            self.announce("Moved \(going.count) tabs to \(destination.name)")
            if show { self.switchSpace(to: id) }
        }
        let store = directory.store(for: id)
        let checking = members.filter { !$0.shy && $0.store !== store }
        guard !checking.isEmpty else { return complete() }
        pageReads.observe(PageDrafts.any(in: checking).receive(on: DispatchQueue.main)) { answer in
            answer.sink { unsaved in
                guard unsaved else { return complete() }
                let questions = self.windows.questions
                let choice = questions.sure(
                    "Move Tabs?",
                    detail: "A page among these tabs has unsaved form entries. They will reopen in “\(destination.name)” with that Space’s sign-ins, so the entries may be lost.",
                    confirm: "Move"
                )
                questions.replies.observe(choice) { $0.sink(receiveValue: complete) }
            }
        }
    }

    /// A tab carried from one space's panel to another's (SpacesSpread.swift):
    /// from the space on screen, Move to Space as it is; from any other, out
    /// of that space's row and into the other's, or onto the screen's row,
    /// reopening with the other's sign-ins where they differ, as Move to
    /// Space reopens it, and asking first only when the page has unsaved
    /// form entries. Not a pin: a pin is its space's, in its pins' list.
    func move(_ tab: Tab, from source: UUID, toSpace target: UUID, arrival: MoveArrival = .followActive, then: (() -> Void)? = nil) {
        guard prefs.usesSpaces, !privateWindow, source != target, tab.pin == nil, !tab.everywhere, !tab.bench,
              spaces.contains(where: { $0.id == target }),
              tab.address.flatMap({ Browser.extensionHost(of: $0) }) == nil
        else { return }
        if source == spaceID { return move(tab, toSpace: target, arrival: arrival, then: then) }
        guard parked[source]?.tabs.contains(where: { $0.id == tab.id }) == true,
              let destination = spaces.first(where: { $0.id == target }) else { return }
        let complete: () -> Void = { [weak self, weak tab] in
            guard let self, let tab, self.parked[source]?.tabs.contains(where: { $0.id == tab.id }) == true else { return }
            self.finishParkedMove(tab, from: source, to: destination)
            then?()
        }
        guard !tab.shy, tab.store !== directory.store(for: target) else { return complete() }
        pageReads.observe(tab.unsaved()) { answer in
            answer.sink { unsaved in
                guard unsaved else { return complete() }
                let questions = self.windows.questions
                let choice = questions.sure(
                    "Move Tab?",
                    detail: "This page has unsaved form entries. It will reopen in “\(destination.name)” with that Space’s sign-ins, so the entries may be lost.",
                    confirm: "Move"
                )
                questions.replies.observe(choice) { $0.sink(receiveValue: complete) }
            }
        }
    }

    /// A tab's cross on a space's panel (SpacesSpread.swift): on screen,
    /// closed as the column's cross closes it; in a space off screen, taken
    /// out of that space's row, its neighbour in front there if it was, and
    /// kept for ⇧⌘T as any tab closed is. Not a pin, which is put down rather
    /// than closed, and only where it stands.
    func closeFromSpread(_ id: UUID, in space: UUID) {
        if space == spaceID {
            guard let tab = tabs.first(where: { $0.id == id }), tab.pin == nil else { return }
            return close(tab)
        }
        guard let tab = parked[space]?.tabs.first(where: { $0.id == id }), tab.pin == nil,
              tab.reviewMarkdownChanges(), var row = parked[space],
              let index = row.tabs.firstIndex(where: { $0 === tab }) else { return }
        row.tabs.remove(at: index)
        let pair = row.splits.first { $0.contains(id) }
        row.splits.removeAll { $0.contains(id) }
        if row.active == id {
            let partner = pair.flatMap { pair in row.tabs.first { $0.id == pair.partner(of: id) } }
            let after = row.tabs[index...].first { $0.pin == nil }
            let before = row.tabs[..<index].last { $0.pin == nil }
            row.active = (partner ?? after ?? before ?? row.tabs.first)?.id
        }
        parked[space] = row
        remember(tab, at: index)
        tab.close()
        writeSession(now: true, space: space, row: row)
    }

    /// The move itself, for a tab in a space not on screen: its pair, group
    /// and folder stay behind, as finishMove leaves them; the one in front
    /// there, if it was that, passes to its neighbour.
    private func finishParkedMove(_ tab: Tab, from source: UUID, to destination: Space,
                                  group: TabGroup? = nil, quietly: Bool = false) {
        guard var from = parked[source], let index = from.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        from.tabs.remove(at: index)
        from.splits.removeAll { $0.contains(tab.id) }
        if from.active == tab.id {
            let after = from.tabs[index...].first { $0.pin == nil }
            let before = from.tabs[..<index].last { $0.pin == nil }
            from.active = (after ?? before ?? from.tabs.first)?.id
        }
        // A group lasts as long as its tabs: left empty there, it goes.
        if let left = tab.groupID, !from.tabs.contains(where: { $0.groupID == left }) {
            from.groups = (from.groups ?? readRow(source).groups)?.filter { $0.id != left }
        }
        parked[source] = from
        // Its group stays behind, unless the whole group is going, which
        // goes along as it is (moveGroup(_:from:toSpace:)).
        tab.groupID = group?.id
        tab.pinFolder = nil
        tab.rehome(in: destination.id)
        if destination.id == spaceID {
            // Onto the row on screen, last, and not brought to the front:
            // the panels are what is being looked at.
            if let group, !tabGroups.contains(where: { $0.id == group.id }) { tabGroups.append(group) }
            prepare(tab)
            tabs.append(tab)
            if activeID == nil { activeID = tab.id }
            if !quietly { writeSession(now: true) }
        } else {
            var row = parked[destination.id] ?? loadRow(destination.id)
            if let group {
                var groups = row.groups ?? readRow(destination.id).groups ?? []
                if !groups.contains(where: { $0.id == group.id }) { groups.append(group) }
                row.groups = groups
            }
            row.tabs.append(tab)
            if row.active == nil { row.active = tab.id }
            parked[destination.id] = row
            if !quietly { writeSession(now: true, space: destination.id, row: row) }
        }
        guard !quietly else { return }
        writeSession(now: true, space: source, row: from)
        announce("Moved to \(destination.name)")
    }

    /// A group carried from one space's panel to another's (SpacesSpread.swift):
    /// every tab of it, in its order, into the other space, where it is the
    /// same group, its name, colour and fold kept, after that space's own.
    /// From the space on screen, Move Group to Space as it is; from any other,
    /// each tab as a tab carried from there goes, asked once over unsaved form
    /// entries. One with no tabs yet (Add new Group) goes as its heading alone.
    func moveGroup(_ id: UUID, from source: UUID, toSpace target: UUID) {
        guard prefs.usesSpaces, prefs.usesTabGroups, !privateWindow, source != target,
              let destination = spaces.first(where: { $0.id == target }) else { return }
        let sourceGroups = source == spaceID ? tabGroups : parked[source]?.groups ?? readRow(source).groups ?? []
        guard let group = sourceGroups.first(where: { $0.id == id }) else { return }
        let row = source == spaceID ? tabs : parked[source]?.tabs ?? []
        let members = row.filter { $0.groupID == id && $0.pin == nil && !$0.bench && !$0.everywhere
            && $0.address.flatMap({ Browser.extensionHost(of: $0) }) == nil }
        guard !members.isEmpty else { return moveEmptyGroup(group, from: source, to: target) }
        if source == spaceID { return move(group: id, toSpace: target) }
        let complete: () -> Void = { [weak self] in
            guard let self else { return }
            let going = members.filter { tab in self.parked[source]?.tabs.contains { $0.id == tab.id } == true }
            guard !going.isEmpty else { return }
            for tab in going { self.finishParkedMove(tab, from: source, to: destination, group: group, quietly: true) }
            if let from = self.parked[source] { self.writeSession(now: true, space: source, row: from) }
            if target == self.spaceID {
                self.writeSession(now: true)
            } else if let to = self.parked[target] {
                self.writeSession(now: true, space: target, row: to)
            }
            self.announce("Moved \(group.name) to \(destination.name)")
        }
        let store = directory.store(for: target)
        let checking = members.filter { !$0.shy && $0.store !== store }
        guard !checking.isEmpty else { return complete() }
        pageReads.observe(PageDrafts.any(in: checking).receive(on: DispatchQueue.main)) { answer in
            answer.sink { unsaved in
                guard unsaved else { return complete() }
                let questions = self.windows.questions
                let choice = questions.sure(
                    "Move Group?",
                    detail: "A page in this group has unsaved form entries. The group will reopen in “\(destination.name)” with that Space’s sign-ins, so the entries may be lost.",
                    confirm: "Move"
                )
                questions.replies.observe(choice) { $0.sink(receiveValue: complete) }
            }
        }
    }

    /// A group with no tabs yet carried to another space: its heading
    /// alone, out of the one and after the other's groups. Kept, as any
    /// empty group, until a tab is in it or Search starts again.
    private func moveEmptyGroup(_ group: TabGroup, from source: UUID, to target: UUID) {
        if source == spaceID {
            tabGroups.removeAll { $0.id == group.id }
        } else {
            var row = parked[source] ?? loadRow(source)
            row.groups = (row.groups ?? readRow(source).groups ?? []).filter { $0.id != group.id }
            parked[source] = row
        }
        if target == spaceID {
            if !tabGroups.contains(where: { $0.id == group.id }) { tabGroups.append(group) }
        } else {
            var row = parked[target] ?? loadRow(target)
            var groups = row.groups ?? readRow(target).groups ?? []
            if !groups.contains(where: { $0.id == group.id }) { groups.append(group) }
            row.groups = groups
            parked[target] = row
        }
    }

    @discardableResult
    private func finishMove(_ tab: Tab, toSpace id: UUID, group: TabGroup? = nil, quietly: Bool = false,
                            spacesOff: Bool = false, keepingFolder: Bool = false, front: Bool = false) -> Bool {
        guard prefs.usesSpaces || spacesOff, !privateWindow, id != spaceID,
              let destination = spaces.first(where: { $0.id == id }),
              let index = tabs.firstIndex(where: { $0.id == tab.id })
        else { return false }
        if let web = tab.built { cancelDisplay(for: web) }
        // Its peek, hidden or not, doesn't follow it to another space.
        closePeek(for: tab)
        let partner = split(for: tab).flatMap { pair in tabs.first { $0.id == pair.partner(of: tab.id) } }
        leaveSplit(tab)

        if floating == tab.id { land() }
        if pictured == tab.id { pictured = nil }
        if editingTab == tab.id { cancelTabEdit() }
        if activeID == tab.id {
            if let partner {
                select(partner, floatPrevious: false)
            } else if tabs.count > 1 {
                select(tabs[index == tabs.count - 1 ? index - 1 : index + 1], floatPrevious: false)
            } else {
                activeID = nil
            }
        }
        tabs.remove(at: index)
        removeEmptyGroup(tab.groupID)
        if tabs.isEmpty { adopt(Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))) }

        tab.rehome(in: id)
        // Its group stays behind: the space it goes to has groups of its own
        // — unless the whole group is going (Move Group to Space).
        tab.groupID = group?.id
        var row = parked[id] ?? loadRow(id)
        if let group {
            var groups = row.groups ?? readRow(id).groups ?? []
            if !groups.contains(where: { $0.id == group.id }) { groups.append(group) }
            row.groups = groups
        }
        // A pin is that space's pin from now on, in pins.json too: kept only
        // in its row, the next look at the space's pins (another window's
        // change, a change to the shared pins, or a relaunch before the space
        // was opened) found it in no list and closed it.
        // Squares ahead of rows there too (see Browser.tiered).
        // Its folder stays behind, as its group does: at the top of the rows
        // there — unless the whole folder is going (Move Folder to Space).
        if !keepingFolder { tab.pinFolder = nil }
        if tab.pin != nil, !tab.everywhere, let pin = pinDefs([tab]).first {
            let defs = windows.pins.defs(id).filter { $0.id != pin.id } + [pin]
            windows.pins.set(id, defs.filter { $0.listed != true } + defs.filter { $0.listed == true }, from: self)
        }
        let squares = row.tabs.filter { $0.pin != nil && !$0.listed }.count
        let pins = row.tabs.firstIndex { $0.pin == nil } ?? row.tabs.count
        let place = tab.pin == nil ? row.tabs.count : (tab.listed ? pins : squares)
        row.tabs.insert(tab, at: place)
        if row.active == nil || front { row.active = tab.id }
        parked[id] = row

        guard !quietly else { return true }
        writeSession(now: true)
        writeSession(now: true, space: id, row: row)
        announce("Moved to \(destination.name)")
        return true
    }

    /// Personal's home moved to another space while spaces are off (iCloud
    /// sync taking the first space the other devices show, idea 1457): this
    /// window, showing the old home, goes to the new one, and the tabs open
    /// here go with it, groups and all, the one in front still in front.
    /// Nothing is left behind but an empty tab, which goes with the row.
    /// Only between spaces signed in alike, so no page reopens signed out.
    func followHome(from old: UUID) {
        let home = homeSpaceID
        guard !isPopup, !websitePopup, !prefs.usesSpaces, spaceID == old, home != old,
              spaces.contains(where: { $0.id == home }), directory.store(for: home) === directory.store(for: old)
        else { return }
        let front = activeID
        let groups = tabGroups
        let going = tabs.filter { $0.pin == nil && !$0.bench && !($0.isBlank && $0.pending == nil) }
        for tab in going {
            finishMove(tab, toSpace: home, group: groups.first { $0.id == tab.groupID }, quietly: true, spacesOff: true)
        }
        if let front, parked[home]?.tabs.contains(where: { $0.id == front }) == true { parked[home]?.active = front }
        enter(home)
        // The old home's row, an empty tab at most now: closed, as spaces
        // turned off close the others' (leaveSpaces), and its file emptied
        // after the row enter() wrote, so nothing comes back from it.
        for tab in parked.removeValue(forKey: old)?.tabs ?? [] { tab.close() }
        writeRow(old, Session.Shape(tabs: [], active: 0), now: true)
        writeSession(now: true)
    }
}
