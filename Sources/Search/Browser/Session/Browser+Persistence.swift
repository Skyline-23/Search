import SwiftUI

extension Browser {
    // MARK: - this window's rows, wherever they are kept

    /// A space's row as saved: the session files' for the oldest window,
    /// this window's own record for any other.
    func readRow(_ space: UUID) -> Session.Shape {
        usesFiles ? windows.sessions.read(space) : (record.rows[space.uuidString] ?? Session.Shape(tabs: [], active: 0))
    }

    func writeRow(_ space: UUID, _ shape: Session.Shape, now: Bool) {
        if usesFiles {
            windows.sessions.write(space, shape, now)
        } else {
            record.rows[space.uuidString] = shape
            if now { windows.save(now: true) } else { windows.saveSoon() }
        }
    }

    /// Every row this window has, by space: the one on screen, the parked
    /// ones, and those saved but not brought up this time. `keeping`, for
    /// a window going away (Windows.retire): each open tab's history too, so
    /// ⇧⌘T brings the window back with Back and Forward where they were.
    func allRows(keeping: Bool = false) -> [String: Session.Shape] {
        var rows: [String: Session.Shape] = [:]
        for space in spaces {
            let saved = readRow(space.id)
            if !saved.tabs.isEmpty { rows[space.id.uuidString] = saved }
        }
        // Tabs lifted into small windows, as writeSession writes them: in a
        // window after the first, its rows are its record (Windows.save).
        // Not for a window going away (`keeping`): ⇧⌘T bringing it back
        // would bring them twice.
        func aside(_ space: UUID, _ row: [Tab]) -> [Tab] { keeping ? [] : lifted(from: space, besides: row) }
        rows[spaceID.uuidString] = session(tabs, active: activeID, groups: tabGroups, splits: splits, keeping: keeping,
                                           aside: aside(spaceID, tabs))
        for (space, row) in parked {
            rows[space.uuidString] = session(row.tabs, active: row.active, groups: row.groups ?? readRow(space).groups,
                                             splits: row.splits, keeping: keeping, aside: aside(space, row.tabs))
        }
        return rows
    }

    /// The oldest window closed: this one is the oldest now, and its rows go
    /// into the session files, every space's — an empty row where it has
    /// none, or the closed window's would come back there.
    func becomePrimary() {
        takeFiles()
        defaults.set(spaceID.uuidString, forKey: "space.current")
        // SwiftUI's window, opened next launch, comes back where this one is.
        window?.saveFrame(usingName: Browsers.sceneID)
    }

    /// The oldest window of its profile closed: this one's rows go into the
    /// profile's session files, every space's — an empty row where it has
    /// none, or the closed window's would come back there.
    func takeFiles() {
        guard !usesFiles else { return }
        let rows = allRows()
        usesFiles = true
        for space in spaces {
            windows.sessions.write(space.id, rows[space.id.uuidString] ?? Session.Shape(tabs: [], active: 0), true)
        }
        record.rows = [:]
    }

    /// The last window of its profile closing, others open: its rows stay
    /// in the profile's files, written now, and nothing it does from here on
    /// touches them — the next window of the profile opens with its tabs.
    func leaveFiles() {
        guard usesFiles else { return }
        flushSession()
        record.rows = allRows()
        usesFiles = false
    }

    /// Its window closed for good, with others open: every page let go.
    func closeAll() {
        popovers.close(in: self)
        activeCapture?.close()
        snapping = false
        ownBoxWatch = nil
        pageReads.cancelAll()
        credentials.cancelProofs()
        passwordList.close()
        typing.query.cancel()
        typing.tabQuery.cancel()
        // Before it stops being one of the windows listing the same tabs.
        handOffLivePages()
        retired = true
        columnMotion.resetEdge()
        cancelSpaceCreation()
        stopAwayWatch()
        dozing?.invalidate()
        dozing = nil
        pressure?.cancel()
        pressure = nil
        cancelDisplay()
        cancelCapture()
        for questions in prompts.heldDialogs.values { questions.forEach { $0.dismiss() } }
        prompts.heldDialogs = [:]
        dropQuestions()
        if floating != nil { land(covering: false) }
        if pictured != nil { unpicture() }
        closeAllPeeks()
        closeSidePanel()
        pageServices.panels.forget(in: self)
        for tab in tabs + parkedTabs { tab.close() }
        parked = [:]
        splits = []
        tabs = []
    }

    /// `aside`: tabs lifted into small windows, written after the row and
    /// marked as theirs (see dropLifted).
    func session(_ tabs: [Tab], active id: Tab.ID?, groups: [TabGroup]? = nil, splits: [TabSplit] = [],
                         keeping: Bool = false, aside: [Tab] = []) -> Session.Shape {
        var entries: [Session.Entry] = []
        // A row with nothing in front — a space not yet gone to since a fresh
        // start — stays that way in its file, rather than its first tab (a
        // pin) coming to the front next time.
        var active = id == nil ? -1 : 0
        var indices: [Tab.ID: Int] = [:]
        // The pages on screen are the same for the whole save, including
        // when this row belongs to a space in the background.
        let visible = visibleTabIDs
        let liftedIDs = Set(aside.map(\.id))
        for tab in tabs + aside {
            guard kept(tab), let url = tab.pending ?? tab.address ?? tab.page?.url else { continue }
            if tab.id == id { active = entries.count }
            indices[tab.id] = entries.count
            entries.append(Session.Entry(
                url: url.absoluteString, title: tab.title, pin: tab.pin, name: tab.name,
                home: tab.pin == nil ? nil : tab.home?.absoluteString, groupID: tab.groupID,
                pinID: tab.pin == nil ? nil : tab.pinID,
                // A page on screen is being looked at now, not when it was
                // arrived at: quitting on it is leaving it.
                touched: visible.contains(tab.id) ? Date() : tab.touched,
                letGo: tab.pin == nil ? tab.letGo : nil,
                listed: tab.pin != nil && tab.listed ? true : nil,
                muted: tab.muted,
                // Asked for only when the window goes: reading it for every
                // tab at every save would be work for nothing.
                keepsake: keeping ? tab.keepsake.map(Keepsake.init) : nil,
                // Only with Same tabs in every window on: off, the file is
                // what it always was.
                twinID: prefs.mirrorsTabs && twinnable(tab) ? tab.twinID : nil,
                lifted: liftedIDs.contains(tab.id) ? tab.id : nil,
                unseen: tab.pin != nil && !tab.looked && !visible.contains(tab.id) ? true : nil
            ))
        }
        // The tab you were on isn't kept — a private one: the one kept just
        // before it comes back in front, not the first of the row. An empty
        // one stays an empty one, beside the pins (see frontBlank): the tab
        // just before it is the last of the row, often the last page of a
        // folded group, which then came out of its folder in front.
        if let id, let at = tabs.firstIndex(where: { $0.id == id }), indices[id] == nil {
            active = tabs[at].isBlank && !tabs[at].shy ? -1 : max(0, tabs[..<at].filter(kept).count - 1)
        }
        let keptGroups = groups.map { groups in
            guard !groups.isEmpty else { return groups }
            // Only pages actually written can keep their group alive.
            let present = Set(entries.lazy.compactMap(\.groupID))
            return groups.filter { present.contains($0.id) }
        }
        // The pages of a split that are in the file: an empty page, or a
        // private one, isn't written. Two or more left stay a split, their
        // shares made up between them; one alone comes back as a tab.
        let savedSplits = splits.compactMap { pair -> Session.Split? in
            // The pages not written go as a closed page goes, the others
            // keeping their places and taking its room (TabSplit.remove).
            var kept = pair
            for id in pair.tabs where indices[id] == nil { kept.remove(id) }
            let places = kept.tabs.compactMap { indices[$0] }
            guard places.count >= 2, places.count == kept.tabs.count,
                  places == Array(places[0]..<places[0] + places.count) else { return nil }
            return Session.Split(tabs: places, axis: kept.axis, sizes: kept.sizes,
                                 focused: pair.focused.flatMap { indices[$0] },
                                 lanes: kept.isFlat ? nil : kept.lanes,
                                 across: kept.isFlat ? nil : kept.across)
        }
        return .init(tabs: entries, active: active, groups: keptGroups, splits: savedSplits)
    }

    /// Whether a tab goes into the session: not a private one or the
    /// bench's, and only a web page, local file or one of Search's own pages.
    /// A sleeping view is blank, so `pending` must win or its page disappears.
    func kept(_ tab: Tab) -> Bool {
        // A tab holding an extension's sign-in answer (Tab.hold) carries its
        // code in the address: that is never written down.
        let url = tab.pending ?? tab.address
        return !tab.shy && !tab.bench && tab.held == nil
            && (url?.scheme?.hasPrefix("http") == true || url?.isFileURL == true || tab.page != nil)
    }

    /// Another space's row. Its groups are the ones in its own file, the
    /// only place a space off screen keeps them: written without them, the
    /// space would lose every group it had.
    func writeSession(now: Bool, space: UUID, row: Parked) {
        let groups = row.groups ?? readRow(space).groups
        writeRow(space, session(row.tabs, active: row.active, groups: groups, splits: row.splits,
                                aside: lifted(from: space, besides: row.tabs)), now: now)
        twinsSoon()
    }

    /// The session written a moment from now, for other files.
    func writeSessionSoon() { rememberSession() }

    func rememberSession() {
        // The other windows hear at once; the file waits a moment.
        twinsSoon()
        guard !remembering else { return }
        remembering = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            remembering = false
            writeSession()
        }
    }

    /// The app is quitting. Whatever the debounce above was waiting out, it
    /// stops waiting: this writes straight to disk, on the thread asking to
    /// quit, before there is a process left to finish the wait on its behalf.
    ///
    /// Every space this window holds in memory too, not only the one on
    /// screen (idea 1633): a row parked in memory can hold what its file
    /// doesn't yet — open tabs an import put there (takeAsleep), pins that
    /// came from another window — and the next launch reads the file. Never
    /// an empty row over a file that has tabs: a row emptied by hand, or by
    /// tabs closing themselves, was written then (closeParked), so an empty
    /// one here is one that was never read, not tabs you closed.
    func flushSession() {
        writeSession(now: true)
        guard regularWindow, !retired else { return }
        for (space, row) in parked where space != spaceID {
            if !row.tabs.contains(where: kept), !readRow(space).tabs.isEmpty { continue }
            writeSession(now: true, space: space, row: row)
        }
    }
}
