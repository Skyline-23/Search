import Combine
import AppKit
import WebKit

extension Browser {
    // MARK: - a tab to another window

    /// Whether Move to Window can take the tab there: another window of
    /// this profile, and the private window only for a private tab. Never
    /// out of the private window, the one place its tabs are kept.
    func acceptsMove(of tab: Tab, to destination: Browser) -> Bool {
        !privateWindow && destination !== self && !destination.isPopup && destination.profileID == profileID
            && (!destination.privateWindow || tab.shy)
    }

    /// The tab's menu: Move to New Window, or to another window. The tab
    /// goes as it is, page and all, into the other window's row after the
    /// tab it's on, in front there; into a space with other sign-ins it
    /// reopens with those, as Move to Space does. Not a pin: pins are
    /// already in every window.
    func moveToWindow(_ tab: Tab, _ target: Browser?, at point: NSPoint? = nil) {
        moveToWindow([tab], target, at: point)
    }

    /// Several tabs carried together: receive all of them before opening the
    /// new window, so one drag makes one destination and keeps their order.
    func moveToWindow(_ moving: [Tab], _ target: Browser?, at point: NSPoint? = nil,
                      checkDraft: @MainActor (Tab) -> AnyPublisher<Bool, Never> = { $0.unsaved().eraseToAnyPublisher() }) {
        func canMove() -> Bool {
            guard !retired, !shut, !moving.isEmpty, moving.allSatisfy({ tab in
                tab.pin == nil && !tab.bench && tabs.contains { $0 === tab }
            }) else { return false }
            guard let target else { return !privateWindow && (tabs.count > 1 || moving.contains { !$0.isBlank }) }
            return target !== self && !target.retired && !target.shut && moving.allSatisfy { acceptsMove(of: $0, to: target) }
        }
        guard canMove() else { return }

        // A new window opens in this space. In an existing window only pages
        // rebuilt with different sign-ins can lose a draft. A twin brings the
        // other window to this space instead, leaving the page here.
        let from = spaceID, to = target?.spaceID ?? spaceID
        let store = directory.store(for: to)
        let checking = moving.filter { tab in
            guard let target, !tab.shy, tab.store !== store, tab.built != nil else { return false }
            return !canShowTwin(tab, in: target)
        }
        guard let target, !checking.isEmpty else {
            finishWindowMove(moving, target, at: point)
            return
        }

        // Keep the whole selection in place until the pages have answered
        // and the user has agreed. Either window might have changed by then.
        func stillHere() -> Bool {
            spaceID == from && target.spaceID == to && directory.store(for: to) === store && canMove()
        }
        func go() {
            guard stillHere() else { return }
            finishWindowMove(moving, target, at: point)
        }
        pageReads.observe(PageDrafts.any(in: checking, read: checkDraft)) { answer in
            answer.sink { unsaved in
                guard unsaved else { return go() }
                guard stillHere() else { return }
                let questions = self.windows.questions
                let choice = questions.sure(
                    moving.count == 1 ? "Move Tab?" : "Move Tabs?",
                    detail: "A page with unsaved form entries will reopen in “\(target.space.name)” with that Space’s sign-ins. The entries may be lost.",
                    confirm: "Move"
                )
                questions.replies.observe(choice) { $0.sink(receiveValue: go) }
            }
        }
    }

    private func finishWindowMove(_ moving: [Tab], _ target: Browser?, at point: NSPoint?) {
        let destination = target ?? windows.makeWindow(record: newWindowRecord())
        for tab in moving {
            // With Same tabs in every window, it is there already: that window
            // goes to it, and this one keeps it (see Twins.swift).
            if !showTwin(tab, in: destination) {
                detach(tab)
                destination.receive(tab)
            }
        }
        if target == nil {
            // Dragged out: the new window where the tab was let go, its row
            // under the hand.
            let frame = point.map { p -> NSRect in
                let size = window?.frame.size ?? NSSize(width: 1180, height: 780)
                let placed = NSRect(x: p.x - 120, y: p.y - size.height + 20, width: size.width, height: size.height)
                // Inside the screen it lands on: let go over a page near the
                // bottom of the screen, a window this size hung off it.
                guard let screen = (NSScreen.screens.first { $0.frame.contains(p) } ?? window?.screen)?.visibleFrame
                else { return placed }
                return Browser.keep(placed, in: screen)
            }
            windows.open(destination, frame: frame)
        } else {
            destination.window?.makeKeyAndOrderFront(nil)
        }
    }

    /// A tab dragged out of the row and let go outside this window: into
    /// the window it was let go over, or a new one there, as in Chrome and
    /// Safari. False when it was let go over this window, where the drag
    /// keeps its meaning, or can't leave (a pin).
    ///
    /// `tearing`: pulled down out of the row across the top, or out to the
    /// side of the column, and let go over this window's own page: a window
    /// of its own there too, as Chrome and Safari do (#734). A window that fills the screen has no outside to
    /// let go in, so before, a tab couldn't leave it by dragging at all.
    /// Another Search window in front of the page there takes it instead.
    func dragOut(_ tab: Tab, at point: NSPoint = NSEvent.mouseLocation, tearing: Bool = false) -> Bool {
        guard tab.pin == nil, !tab.bench, !privateWindow else { return false }
        let past = isPastEdge(point)
        guard past || tearing else { return false }
        // The tabs picked with it go along (#2042); a tab alone goes alone,
        // its split's other page staying here as before (carried would bring it).
        let picked = pickedTabs
        let moving = picked.count > 1 && picked.contains(where: { $0.id == tab.id })
            ? carried(with: tab).filter { $0.pin == nil && !$0.bench } : [tab]
        guard !moving.isEmpty else { return false }
        let takes = { (destination: Browser) in moving.allSatisfy { self.acceptsMove(of: $0, to: destination) } }
        // A window that can't take them is passed over, as a popup is. Over
        // this one, only a window in front of it at that point counts.
        let over: Browser?
        if past {
            over = windows.all.first { $0.isOpen && takes($0) && $0.window?.frame.contains(point) == true }
        } else {
            over = Browser.front(at: point, among: windows.all.filter { $0.isOpen && $0.window?.frame.contains(point) == true })
                .flatMap { $0 !== self && takes($0) ? $0 : nil }
        }
        guard canTearOff(moving, to: over) else { return false }
        // After the drag has let go, not inside it.
        DispatchQueue.main.async { [weak self] in self?.moveToWindow(moving, over, at: point) }
        return true
    }

    /// Whether `moving`, dragged out, can leave this window for `over`, or
    /// for a new window when nil. Into a new window, a real page can go even
    /// as the last tab, a blank tab taking its place here, as Move to New
    /// Window does (#2036); a lone blank tab stays put.
    func canTearOff(_ moving: [Tab], to over: Browser?) -> Bool {
        over != nil || tabs.count > moving.count || moving.contains { !$0.isBlank }
    }

    /// Of the windows at a point, the one in front.
    static func front(at point: NSPoint, among browsers: [Browser]) -> Browser? {
        let order = NSApp.orderedWindows
        return browsers.min { a, b in
            (a.window.flatMap { order.firstIndex(of: $0) } ?? .max) < (b.window.flatMap { order.firstIndex(of: $0) } ?? .max)
        }
    }

    /// A window's frame moved as little as it takes to sit inside `screen`;
    /// one larger than the screen keeps its top left corner on it.
    nonisolated static func keep(_ frame: NSRect, in screen: NSRect) -> NSRect {
        var kept = frame
        kept.origin.x = min(max(frame.minX, screen.minX), max(screen.minX, screen.maxX - frame.width))
        kept.origin.y = max(min(frame.minY, screen.maxY - frame.height), screen.minY)
        if kept.maxY > screen.maxY { kept.origin.y = screen.maxY - frame.height }
        return kept
    }

    /// Out of this window, with a little slack: a tab let go there leaves it.
    func isPastEdge(_ point: NSPoint) -> Bool {
        guard let window else { return false }
        return !window.frame.insetBy(dx: -12, dy: -12).contains(point)
    }

    /// A lifted tab's small window was closed, or the tab was kept: the
    /// space it came from forgets it. The space on screen and a parked one
    /// are written again without it. One only on disk loses the entry
    /// written for this tab, found by its mark (Session.Entry.lifted): two
    /// tabs can have the same address, and only one of them was lifted.
    func dropLifted(_ tab: Tab, from space: UUID) {
        if space == spaceID {
            writeSession(now: true)
        } else if let row = parked[space] {
            writeSession(now: true, space: space, row: row)
        } else {
            var saved = readRow(space)
            let count = saved.tabs.count
            saved.tabs.removeAll { $0.lifted == tab.id }
            // Not there, as in a space deleted since: nothing to write.
            if saved.tabs.count < count { writeRow(space, saved, now: true) }
        }
    }

    /// Whether Open in Small Window can take this tab: a page of the row,
    /// not a pin (the row's), not a private tab, and a bench tab only on a
    /// test run. The menus ask this too, so they agree with what it does.
    func liftable(_ tab: Tab) -> Bool {
        !isPopup && tab.pin == nil && !tab.shy && tab.isWeb && (!tab.bench || Store.testing)
            && tabs.contains { $0.id == tab.id }
    }

    /// A lifted tab's small window closed: ⇧⌘T brings it back, at the end
    /// of the row, as it would a tab closed there.
    func rememberLifted(_ tab: Tab) { remember(tab, at: tabs.count) }

    /// Into the small window a link from another app uses (see Little.swift):
    /// the page as it is, beside this window. Open in Search puts it back.
    /// A pin stays: it is the row's. A bench tab only on a test run.
    func openInLittleWindow(_ tab: Tab) {
        guard liftable(tab) else { return }
        // A tab asleep, or not yet woken since launch, has only its address:
        // the small window draws the page, so the page is loaded first.
        if !tab.wake() { tab.revive() }
        // Its video, in macOS's picture in picture, comes back into the page
        // first: once out of the row, nothing here could bring it back.
        if pictured == tab.id || tab.inPictureInPicture {
            unpicture(tab)
            // WebKit's answer may come after the tab has left the row.
            tab.setPictureInPicture(false)
        }
        detach(tab)
        windows.littleWindows.show(tab, for: self, front: !Store.testing, lifted: true)
        writeSession(now: true)
    }

    /// Out of this row, not closed: it is on its way to another window.
    private func detach(_ tab: Tab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        // Its peek, hidden or not, doesn't follow it to another window.
        closePeek(for: tab)
        if let web = tab.built { cancelDisplay(for: web) }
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
        spaceMotion.rowKeys[tab.id] = nil
        tabs.remove(at: index)
        removeEmptyGroup(tab.groupID)
        tab.groupID = nil
        if tabs.isEmpty { adopt(Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))) }
        writeSession(now: true)
    }

    /// In this row, `incoming` takes `outgoing`'s place: the same tab of
    /// every window's row, its page coming to this window or going to
    /// another (Move the page to the window you're using, see
    /// Twins.takeLivePage). What hangs on the page here goes, as when it
    /// leaves by detach, but its place, its group and its split stay.
    func swap(_ outgoing: Tab, for incoming: Tab) {
        guard let index = tabs.firstIndex(where: { $0.id == outgoing.id }) else { return }
        closePeek(for: outgoing)
        if let web = outgoing.built { cancelDisplay(for: web) }
        // A question up over it here is answered no, as when it leaves a
        // pair (letGoOfTwin). One still held goes with the page
        // (handOverQuestions).
        dropQuestions(for: outgoing.id)
        dropCertificateAsks(for: outgoing.id)
        if floating == outgoing.id { land() }
        if pictured == outgoing.id { pictured = nil }
        if editingTab == outgoing.id { cancelTabEdit() }
        prepare(incoming)
        tabs[index] = incoming
        replaceSplitMember(outgoing.id, with: incoming.id)
        if activeID == outgoing.id { activeID = incoming.id }
        writeSession(now: true)
    }

    /// A tab from another window, in front here. The empty tab a new window
    /// starts with makes way for it.
    func receive(_ tab: Tab) {
        prepare(tab)
        if !tab.shy { tab.rehome(in: spaceID) }
        let blanks = tabs.filter { $0.isBlank && !$0.bench && split(for: $0) == nil }
        tabs.insert(tab, at: placeForNew())
        select(tab, floatPrevious: false)
        if tabs.count - blanks.count == 1 + pinnedCount {
            for blank in blanks { tabs.removeAll { $0 === blank }; blank.close() }
        }
        if let active, active.id == tab.id, tab.asleep { _ = tab.wake() }
        writeSession(now: true)
    }
}
