import Foundation

extension Browser {
    var pinnedCount: Int {
        // Insertion needs only a count, even if nobody draws the row.
        if let indexedRow, indexedRow.membership.valid { return indexedRow.pins.count }
        return tabs.reduce(into: 0) { if $1.pin != nil { $0 += 1 } }
    }

    var currentRow: TabRowIndex {
        if let indexedRow, indexedRow.membership.valid { return indexedRow }
        let index = TabRowIndex(tabs, groups: tabGroups)
        indexedRow = index
        return index
    }

    private var visiblePins: PinRows {
        guard !hidesPins else { return PinRows() }
        return currentRow.display(rows: prefs.showsPinRows, splits: splits, splitView: prefs.splitView)
    }

    /// The pins drawn as squares: those not kept as rows, and every pin
    /// while the rows are off. They come first among the pins, so a
    /// square's place in the grid is its place in the row.
    /// A split pinned whole is one square, at its first page, showing each
    /// of its pages' icons (see PinSquare).
    /// None in a window that leaves its pins out (see Pinless.swift).
    var squarePins: [Tab] { visiblePins.squares }

    /// The pins kept as rows, under the squares (see Tab.listed). None
    /// while the rows are off: they are drawn as squares then.
    var listedPins: [Tab] { visiblePins.listed }

    func pinnedAsRow(_ tab: Tab) -> Bool {
        tab.pin != nil && tab.listed && prefs.showsPinRows
    }

    /// `listed`: as a row under the squares rather than as a square.
    /// A page in Split View brings the rest of its split along, pinned
    /// together, when every page of it can be a pin: one square showing
    /// each page's icon, or one row; otherwise it leaves the split and is
    /// pinned alone.
    func pin(_ tab: Tab, listed: Bool = false) {
        // Pinned where pins are left out, it goes from the row: said so,
        // rather than gone without a word (see Pinless.swift).
        let hadPin = tab.pin != nil
        defer {
            if hidesPins, !hadPin, tab.pin != nil { announce("Pinned. This window leaves its pins out: Window › Show Pins in This Window") }
        }
        if tab.pin == nil, let members = pinnableSplit(tab) {
            for member in members { pin(member, listed: listed, keepingSplit: true) }
            return
        }
        pin(tab, listed: listed, keepingSplit: false)
    }

    /// `keepingSplit`: still in its Split View, for a split pinned whole.
    private func pin(_ tab: Tab, listed: Bool, keepingSplit: Bool) {
        // Drawn again even when the tab stays where it is (see unpin).
        objectWillChange.send()
        // Pins are the space's, kept on disk and shown in every window: a
        // private tab can't be one, or its page would outlive it there.
        // An already-pinned tab stays as it is: pinned with its pair, it
        // stays in the pair.
        // One of Search's own pages (Settings…) only with the split it is
        // in, pinned whole: its address, search://settings, brings it back.
        guard !tab.shy, tab.page == nil || keepingSplit, tab.pin == nil else { return }
        if !keepingSplit { leaveSplit(tab) }
        let previousGroup = tab.groupID
        tab.groupID = nil
        removeEmptyGroup(previousGroup)
        tab.pin = tab.monogram
        // Yours now: no longer only an extension's (Tab.extensionPinned).
        tab.extensionPinned = false
        // A pin's back from its first page goes nowhere.
        armSwipeClose(tab)
        tab.home = tab.pending ?? tab.address ?? tab.page?.url
        // Pinned tabs live at the head of the row, in the order they were
        // pinned, so their letters never move under your hand: a square after
        // the squares, a row after the rows.
        tab.listed = listed
        settlePin(tab)
        // No dialog and no waiting cursor: the letter is taken from the
        // address and applied. Changing it is a separate act, for the day it
        // matters — which is why it is not folded into this one.
        writeSession(now: true)
    }

    /// Pinned by an extension (see Tab.extensionPinned): never a pin of
    /// yours, which is kept in pins.json and synced, but an ordinary tab
    /// moved to the top of the row, under the pins, that extensions read
    /// as pinned. One in a group or a Split View stays where it is.
    func pinForExtension(_ tab: Tab) {
        guard tab.pin == nil, !tab.extensionPinned, tabs.contains(where: { $0 === tab }) else { return }
        tab.extensionPinned = true
        guard tab.groupID == nil, split(for: tab) == nil,
              let from = tabs.firstIndex(where: { $0 === tab }) else { return }
        var row = tabs
        row.remove(at: from)
        row.insert(tab, at: row.filter { $0.pin != nil }.count)
        tabs = row
        writeSession()
    }

    /// The pages of the tab's Split View, when every one of them could be a
    /// pin: web pages or Search's own (Settings beside a page is pinned with
    /// it), none private, none pinned yet.
    func pinnableSplit(_ tab: Tab) -> [Tab]? {
        guard let pair = split(for: tab) else { return nil }
        let members = pair.tabs.compactMap { id in tabs.first { $0.id == id } }
        guard members.count == pair.tabs.count,
              members.allSatisfy({ $0.pin == nil && ($0.isWeb || $0.page != nil) && !$0.shy && !$0.bench })
        else { return nil }
        return members
    }

    /// The Split View a pin is in with other pins alone (see pin),
    /// whether Split View is on or not: off, the pair waits, as other
    /// pairs do.
    func pinnedPair(of tab: Tab) -> TabSplit? {
        guard tab.pin != nil, let pair = splits.first(where: { $0.contains(tab.id) }) else { return nil }
        let members = pair.tabs.compactMap { id in tabs.first { $0.id == id } }
        return members.count == pair.tabs.count && members.allSatisfy({ $0.pin != nil }) ? pair : nil
    }

    /// A square made a row, or a row a square: it keeps its letter, its
    /// page and its home, and moves to the nearer end of its new kind (the
    /// top of the rows, or the end of the squares), so it travels no
    /// further than the line between them.
    func setListed(_ tab: Tab, _ listed: Bool) {
        // A split pinned whole changes kind whole, its pages in their order:
        // a row each, or one square.
        if let pair = pinnedPair(of: tab), !pairChangingKind {
            guard tab.listed != listed else { return }
            pairChangingKind = true
            defer { pairChangingKind = false }
            let members = pair.tabs.compactMap { id in tabs.first { $0.id == id } }
            for member in listed ? members.reversed() : members { setListed(member, listed) }
            return
        }
        guard tab.pin != nil, tab.listed != listed else { return }
        objectWillChange.send()
        if editingPin == tab.id { editingPin = nil }
        tab.listed = listed
        // A square is in no folder (see PinFolders.swift).
        if !listed { tab.pinFolder = nil }
        settlePin(tab, first: listed)
        writeSession(now: true)
    }

    /// A pin put in its place: the squares, then the rows, then everything
    /// else. `first`: at the head of its kind rather than the end.
    private func settlePin(_ tab: Tab, first: Bool = false) {
        guard let here = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        var row = tabs
        row.remove(at: here)
        let squares = row.filter { $0.pin != nil && !$0.listed }.count
        let pins = row.filter { $0.pin != nil }.count
        row.insert(tab, at: tab.listed ? (first ? squares : pins) : squares)
        if !row.elementsEqual(tabs, by: { $0.id == $1.id }) { tabs = row }
    }

    /// The same tabs in another order, for the pin folders
    /// (BrowserPinFolders.swift); anything else is turned away.
    func rearrangeTabs(_ row: [Tab]) {
        guard row.count == tabs.count, Set(row.map(\.id)) == Set(tabs.map(\.id)),
              !row.elementsEqual(tabs, by: { $0.id == $1.id }) else { return }
        tabs = row
    }

    /// The squares ahead of the rows, each kind in its own order. Pins
    /// only; everything else is left as it is.
    static func tiered(_ pins: [Tab]) -> [Tab] {
        pins.filter { !$0.listed } + pins.filter(\.listed)
    }

    /// A pin's page, from the session: the one it was pinned at, or — for a
    /// pin from before pins kept theirs — where it was when it came back.
    static func home(of entry: Session.Entry, at url: URL) -> URL? {
        guard entry.pin != nil else { return nil }
        return entry.home.flatMap(URL.init(string:)) ?? url
    }

    /// A double-click on the pin you are on: back to the page it was pinned
    /// at, as a pin in Arc goes home (#141). Already there, the double-click
    /// changes its letter, as it always did.
    func goHome(_ tab: Tab) {
        guard tab.pin != nil else { return }
        guard let home = tab.home, !Browser.samePage(home, tab.address) else { return editLetter(tab) }
        tab.go(to: home)
        rememberSession()
    }

    /// ⌘-click on a pin: if it has wandered from its home address, moves that
    /// tab into the loose tabs and opens a fresh tab for the pin at its home,
    /// or opens a new tab with the pin's address if it is already at home.
    func commandClickPin(_ tab: Tab) {
        guard tab.pin != nil else { return }
        clearTabSelection()
        if editingPin == tab.id { editingPin = nil }

        let home = tab.home ?? tab.address
        let wandered = tab.home != nil && tab.address != nil && !Browser.samePage(tab.home!, tab.address)

        if wandered, let home {
            let wasActive = activeID == tab.id
            guard let newPin = handOverPin(tab, home: home) else { return }
            newPin.go(to: home)

            if wasActive {
                leaving()
                activeID = newPin.id
                editing = false
                typed = ""
            }
            writeSession(now: true)
            rememberSession()
        } else if let url = home {
            open(url, foreground: false, from: tab)
        }
    }

    /// A fresh tab for the pin, in its place, with everything that makes it
    /// that pin (its id, letter, home, folder, name and every-space mark),
    /// and `tab` let go of as a loose tab at `slot` — the first after the
    /// pins unless given — still holding its page, which nothing loads
    /// again. ⌘-click on a pin that has wandered, and a pin's page going
    /// into Split View (see splittable). The fresh tab goes nowhere yet:
    /// the caller sends it home or lets it sleep there.
    func handOverPin(_ tab: Tab, home: URL, at slot: Int? = nil) -> Tab? {
        guard tab.pin != nil, let pinIndex = tabs.firstIndex(where: { $0.id == tab.id }) else { return nil }
        objectWillChange.send()
        if editingPin == tab.id { editingPin = nil }
        let newPin = Tab(services: pageServices, configuration: pageServices.configuration(space: spaceID))
        prepare(newPin)
        newPin.pin = tab.pin
        newPin.home = home
        newPin.pinID = tab.pinID
        newPin.listed = tab.listed
        newPin.everywhere = tab.everywhere
        newPin.pinFolder = tab.pinFolder
        newPin.name = tab.name
        newPin.pinTitle = tab.pinTitle

        tab.pin = nil
        tab.listed = false
        tab.pinFolder = nil
        tab.home = nil
        tab.pinID = nil
        tab.everywhere = false
        tab.name = nil
        tab.pinTitle = nil

        var row = tabs
        row[pinIndex] = newPin
        let loose = slot ?? row.filter { $0.pin != nil }.count
        row.insert(tab, at: min(loose, row.count))
        tabs = row
        return newPin
    }

    /// Pin menu › Replace Pinned Page with Current URL: where the pin has
    /// wandered becomes the page it goes home to, as Arc's pins can. The
    /// other windows follow through pins.json (see writeSession).
    func rehome(_ tab: Tab) {
        guard tab.pin != nil, let here = tab.address, tab.isWeb,
              !(tab.home.map { Browser.samePage($0, here) } ?? false) else { return }
        objectWillChange.send()
        tab.home = here
        // Its own title now the new page's, as when it was pinned.
        if !tab.title.isEmpty { tab.pinTitle = tab.title }
        writeSession(now: true)
    }

    /// The same page, give or take a trailing slash.
    static func samePage(_ one: URL, _ other: URL?) -> Bool {
        guard let other else { return false }
        func bare(_ url: URL) -> String {
            var text = url.absoluteString
            while text.hasSuffix("/") { text.removeLast() }
            return text
        }
        return bare(one) == bare(other)
    }

    /// Change Letter, or a double-click on the square itself.
    func editLetter(_ tab: Tab) {
        guard tab.pin != nil else { return }
        editingPin = tab.id
    }

    /// Typed into the square. Empty leaves the letter as it was — a pinned tab
    /// with nothing on it would be a blank square you could never identify.
    func letter(_ typed: String, for tab: Tab) {
        guard let first = typed.trimmingCharacters(in: .whitespacesAndNewlines).first else {
            return
        }
        tab.pin = String(first).uppercased()
    }

    func endPinEdit() {
        guard editingPin != nil else { return }
        editingPin = nil
        writeSession(now: true)
    }

    /// A pin away for good in one go: unpinned and closed, as the tab menu's
    /// Delete (#834) and, with Settings › Spaces & Pins › A pinned row's
    /// cross deletes the pin, the row's cross (idea 1453). ⇧⌘T brings it
    /// back as a tab. A pinned pair goes together.
    func deletePin(_ tab: Tab) {
        let members = pinnedPair(of: tab)
            .map { pair in pair.tabs.compactMap { id in tabs.first { $0.id == id } } }
            ?? [tab]
        unpin(tab)
        for member in members where tabs.contains(where: { $0.id == member.id }) {
            close(member)
        }
    }

    /// `keepingSplit`: still in its Split View, for a pinned split carried
    /// out among the tabs whole (see unpinDropped), and for this function
    /// on its way through a pair's other members.
    func unpin(_ tab: Tab, keepingSplit: Bool = false) {
        // The row is drawn again whether or not the tab moves. Unpinning the
        // only tab, or the last pin, leaves it where it is; `tabs` didn't
        // change, only the tab did, and the column went on drawing it as a
        // pinned square — with no letter left, an empty tile — and never as
        // a row (from X).
        objectWillChange.send()
        // Pinned with a pair: both pages come out of the pins, still a
        // Split View among the tabs (the pair acts as a group).
        if !keepingSplit, let pair = pinnedPair(of: tab) {
            let members = pair.tabs.compactMap { id in tabs.first { $0.id == id } }
            for member in members { clearPin(member) }
            // The pair stays side by side where the pins were; move it as
            // one to the head of the loose tabs, in its order.
            let idSet = Set(members.map(\.id))
            var row = tabs.filter { !idSet.contains($0.id) }
            let at = row.firstIndex { $0.pin == nil } ?? row.count
            row.insert(contentsOf: members, at: at)
            if !row.elementsEqual(tabs, by: { $0.id == $1.id }) { tabs = row }
            rememberSession()
            writeSession(now: true)
            return
        }
        clearPin(tab)
        defer { writeSession(now: true) }
        // Back out of the pinned block, to the head of the loose tabs.
        if let here = tabs.firstIndex(where: { $0.id == tab.id }) {
            let home = pinnedCount
            if here != home {
                tabs.move(fromOffsets: IndexSet(integer: here), toOffset: home > here ? home + 1 : home)
            }
        }
        rememberSession()
    }

    /// A tab's pin bits dropped; it stays where it is in the row, so a pair
    /// taken out together keeps its order (see unpin).
    private func clearPin(_ tab: Tab) {
        if editingPin == tab.id { editingPin = nil }
        if tab.everywhere, let id = tab.pinID {
            // One every space shows: out of them all, as unpinning in one
            // window is out of every window.
            tab.everywhere = false
            windows.pins.setShared(windows.pins.shared(profileID).filter { $0.id != id }, from: self)
            for space in Array(parked.keys) { pinsChanged(in: space) }
        }
        tab.pin = nil
        tab.listed = false
        tab.pinFolder = nil
        tab.home = nil
        tab.pinID = nil
        tab.pinTitle = nil
    }
}
