import AppKit

extension Browser {
    // MARK: - the page

    func zoom(by factor: CGFloat) {
        if prefs.spreadPages, spacesSpread, spreadShows != .spaces {
            magnifySpread(by: factor)
            return
        }
        active?.magnify(by: factor)
    }

    func resetZoom() {
        if prefs.spreadPages, spacesSpread, spreadShows != .spaces {
            magnifySpread(to: 1)
            return
        }
        active?.resetZoom()
    }

    var handlesOwnPageZoom: Bool {
        if prefs.spreadPages, spacesSpread, spreadShows != .spaces { return true }
        return active?.page != nil
    }

    private func magnifySpread(by factor: CGFloat) { magnifySpread(to: spreadZoom * factor) }

    private func magnifySpread(to value: CGFloat) {
        let wanted = min(3, max(0.4, value))
        guard abs(wanted - spreadZoom) > 0.004 else { return }
        spreadZoom = wanted
        announce("\(Int((wanted * 100).rounded()))%")
    }

    func toggleReader() {
        if toLittle("view.reader") { return }
        guard let tab = active else { return }
        tab.toggleReader { [weak self] worked in
            guard !worked else { return }
            self?.announce("Nothing to read on this page")
        }
    }

    func reloadTargets(fromOrigin: Bool = false) -> [Tab] {
        if peekInFront, let peekTab { return [peekTab] }
        if !fromOrigin, !selectedTabIDs.isEmpty {
            let picked = pickedTabs
            if !picked.isEmpty { return picked }
        }
        return active.map { [$0] } ?? []
    }

    func reload(fromOrigin: Bool = false) {
        for tab in reloadTargets(fromOrigin: fromOrigin) { tab.reload(fromOrigin: fromOrigin) }
    }

    private var siteDataReloadTab: Tab? {
        littleInFront?.tab ?? (peekInFront ? peekTab : active)
    }

    /// A small window with the keys: the menus' page commands are its page's,
    /// not the tab of this window behind it (#2548, LittleWindow.run).
    var littleInFront: LittleWindow? { LittleWindow.owning(NSApp.keyWindow) }

    /// Hands a page command to the small window in front, if one is.
    func toLittle(_ id: String) -> Bool {
        guard let little = littleInFront else { return false }
        little.run(id)
        return true
    }

    var canClearSiteAndReload: Bool { SiteDataReload.site(at: siteDataReloadTab?.siteDataReloadAddress) != nil }
    func clearSiteAndReload() { siteDataReloadTab?.clearSiteAndReload() }

    func back() { active?.back() }
    func forward() { active?.forward() }

    /// Back / Forward toolbar button click: ⌘-click opens the previous or next
    /// page in a new tab (behind unless ⇧ is held, matching ⌘-clicked links);
    /// a plain click navigates in place (#1924).
    func backClick(from tab: Tab? = nil, modifiers: NSEvent.ModifierFlags? = nil) {
        let flags = modifiers ?? NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        if flags.contains(.command) {
            _ = openHistoryStep(back: true, from: tab, foreground: flags.contains(.shift))
        } else {
            back()
        }
    }

    func forwardClick(from tab: Tab? = nil, modifiers: NSEvent.ModifierFlags? = nil) {
        let flags = modifiers ?? NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        if flags.contains(.command) {
            _ = openHistoryStep(back: false, from: tab, foreground: flags.contains(.shift))
        } else {
            forward()
        }
    }

    /// Opens the previous or next history page in a new tab beside `tab` (#1924).
    @discardableResult
    func openHistoryStep(back: Bool, from tab: Tab? = nil, foreground: Bool = false) -> Tab? {
        guard let tab = tab ?? active, let url = tab.stepURL(back: back) else { return nil }
        return openHistoryURL(url, from: tab, foreground: foreground)
    }

    @discardableResult
    func openHistoryURL(_ url: URL, from tab: Tab? = nil, foreground: Bool = false) -> Tab {
        let source = tab ?? active
        let opened = open(url, foreground: foreground, from: source, mayWait: !foreground, link: true)
        sayOpenedBehind(foreground)
        return opened
    }
}
