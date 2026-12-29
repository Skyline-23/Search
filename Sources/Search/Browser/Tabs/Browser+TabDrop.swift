import AppKit

extension Browser {
    func moveDisplayedTab(_ tab: Tab, to index: Int) {
        let shown = displayedTabs
        guard shown.indices.contains(index),
              let representative = split(for: tab)?.left ?? (tabs.contains(where: { $0.id == tab.id }) ? tab.id : nil),
              let from = shown.firstIndex(where: { $0.id == representative }), from != index else { return }
        let moving = carried(with: tab)
        let ids = Set(moving.map(\.id))
        // The block lands beside the tab nearest the drop that stays put:
        // with several picked, the place dropped on may be one of their own.
        let passed = from < index ? Array(shown[(from + 1)...index].reversed()) : Array(shown[index..<from])
        guard let anchor = passed.first(where: { !ids.contains($0.id) }),
              moving.allSatisfy({ ($0.pin == nil) == (anchor.pin == nil) }), joins(tab, kindOf: anchor) else { return }
        var row = tabs.filter { !ids.contains($0.id) }
        guard let target = row.firstIndex(where: { $0.id == anchor.id }) else { return }
        let targetSize = split(for: anchor)?.tabs.count ?? 1
        row.insert(contentsOf: moving, at: from < index ? target + targetSize : target)
        // Picked tabs from other groups join the carried tab's, or setting
        // the row would put each back in its own (see arrangeGroupedTabs).
        let regrouped = prefs.usesTabGroups && tab.pin == nil
        let previous = regrouped ? Set(moving.compactMap(\.groupID)) : []
        if regrouped { for member in moving { member.groupID = tab.groupID } }
        tabs = row
        for id in previous where id != tab.groupID { removeEmptyGroup(id) }
        rememberSession()
    }

    /// Whether a pin carried onto another may land there. With the rows
    /// shown, a square goes among squares and a row among rows; the menu
    /// moves one between them. With them off every pin is drawn a square,
    /// so one carried across the hidden line becomes the kind it landed
    /// among, which keeps the squares ahead of the rows (see settlePin).
    private func joins(_ tab: Tab, kindOf anchor: Tab) -> Bool {
        guard tab.pin != nil, anchor.pin != nil, tab.listed != anchor.listed else { return true }
        if prefs.showsPinRows { return false }
        // A split pinned whole stays the kind it is, all its pages together.
        if pinnedPair(of: tab) != nil || pinnedPair(of: anchor) != nil { return false }
        tab.listed = anchor.listed
        return true
    }

    func dropTabIntoStrip(_ tab: Tab, before target: Tab?) {
        guard let sourceIndex = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        if let target {
            guard target.id != tab.id,
                  let targetIndex = tabs.firstIndex(where: { $0.id == target.id }),
                  split(for: tab)?.contains(target.id) != true,
                  (tab.pin == nil) == (target.pin == nil), joins(tab, kindOf: target) else { return }
            let targetStart = split(for: target).flatMap { pair in tabs.firstIndex { $0.id == pair.left } } ?? targetIndex
            leaveSplit(tab)
            let previousGroup = tab.groupID
            tab.groupID = target.groupID
            var row = tabs.filter { $0.id != tab.id }
            row.insert(tab, at: sourceIndex < targetStart ? targetStart - 1 : targetStart)
            tabs = row
            removeEmptyGroup(previousGroup)
        } else {
            leaveSplit(tab)
            var row = tabs
            row.remove(at: sourceIndex)
            row.insert(tab, at: tab.pin == nil ? row.count : row.filter { $0.pin != nil && (tab.listed || !$0.listed) }.count)
            tabs = row
        }
        rememberSession()
    }

    /// A link let go of over the tabs becomes a tab among them.
    func take(_ providers: [NSItemProvider]) -> Bool {
        var took = false
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                took = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    // A string loads as a URL too: a group's heading let go
                    // here opened "search-group:…" as a tab (see opens).
                    guard let url, Self.opens(url) else { return }
                    DispatchQueue.main.async { self.open(url, foreground: true) }
                }
            } else if provider.canLoadObject(ofClass: String.self) {
                took = true
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text else { return }
                    DispatchQueue.main.async {
                        guard let url = self.dropped(text) else { return }
                        self.open(url, foreground: true)
                    }
                }
            }
        }
        return took
    }

    /// Where text dropped on the tabs goes, as in Safari and Chrome: an
    /// address that looks like one opens, and any other words are searched
    /// for with the default engine. Never script or an extension's page,
    /// never a file on disk, and never what Search's own rows carry when
    /// they are dragged (a bookmark's, a space's or a tab's id), which can
    /// be let go over the tabs on their way somewhere else.
    func dropped(_ text: String) -> URL? {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty, !Self.ownDrag(words) else { return nil }
        if let url = Address.url(from: words) { return Self.opens(url) ? url : nil }
        return searchURL(for: words)
    }

    /// A link let go over the tabs that may open: never script, nor an
    /// extension's page, which would open with that extension's own powers
    /// (a page decides what a link dragged out of it carries), nor what
    /// Search's own rows carry (ownDrag).
    nonisolated static func opens(_ url: URL) -> Bool {
        !["javascript", "chrome-extension", "webkit-extension"].contains(url.scheme?.lowercased() ?? "")
            && !ownDrag(url.absoluteString)
    }

    /// An id Search's own rows put on the pasteboard as they are dragged:
    /// a bare UUID, or one after a word and a colon ("tab:", "group:").
    nonisolated static func ownDrag(_ text: String) -> Bool {
        let id = text.split(separator: ":", maxSplits: 1).last.map(String.init) ?? text
        guard UUID(uuidString: id) != nil else { return false }
        return id == text || text.dropLast(id.count + 1).allSatisfy { $0.isLetter || $0 == "-" }
    }
}
