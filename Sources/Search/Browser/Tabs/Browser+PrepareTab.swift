import Foundation

extension Browser: TabEventRecipient {
    func prepare(_ tab: Tab) {
        tab.delegate = self
        tab.events = tabEvents
        tab.localFeedback = nil
        armSwipeClose(tab)
    }

    var menuSearchEngine: String? { prefs.engine.name(custom: prefs.customEngine) }
    func isBookmarked(_ tab: Tab) -> Bool { tab.address.map(bookmarks.contains) ?? false }

    func receive(_ event: TabEvent, from tab: Tab) {
        switch event {
        case .playback(let noisy, let stilled):
            heard(tab, noisy: noisy, stilled: stilled)
        case .remember:
            rememberSession()
        case .blankChanged:
            // The active page's chrome follows a Home background (#1807).
            if tab.id == activeID { objectWillChange.send() }
        case .twins:
            twinsSoon()
        case .title(let title):
            // Keep the page's own title in History, never its translation.
            guard !tab.shy, tab.translator == nil, let url = tab.address else { return }
            history(of: tab).retitle(url, title)
        case .keys:
            // Tab can walk from one page's last field into the other pane.
            guard let pair = activeSplit, pair.contains(tab.id), activeID != tab.id else { return }
            focusPane(tab)
        case .link(let address):
            guard prefs.showsLinks, visibleTabIDs.contains(tab.id) else { return }
            linkStatus.show(address, over: tab.built)
        case .notice(let notice):
            if case .zoom(let percent) = notice {
                guard percent != zoomShown else { return }
                zoomShown = percent
            }
            announce(notice.text)
        case .pictureMenu(let url): showImageMenu(for: tab, at: url)
        case .image(let url, let copy):
            guard let web = tab.built else { return }
            if copy { copyImage(at: url, in: tab) } else { downloadImage(at: url, from: web) }
        case .bookmark: bookmark(tab)
        case .ground: toggleGround(tab)
        case .addExtension: addFromStore(tab)
        case .search(let text):
            guard let url = searchURL(for: text) else { return }
            // The source determines whether the new tab is private.
            open(url, foreground: true, from: tab)
        case .goTo(let url): open(url, foreground: true, from: tab)
        case .history(let url, let front): _ = openHistoryURL(url, from: tab, foreground: front)
        case .openLink(let url, let click):
            // Only plain middle-click peeks. ⌘-click may start a group (#2613).
            if click == .middle, middlePeeks(url, from: tab, front: false) { return }
            openClicked(url, click: click, from: tab, view: tab.built)
        case .cross(let url): replace(tab, going: url)
        case .fileLink(let url, let blank):
            if blank { open(url, foreground: true, from: tab) } else { tab.go(to: url) }
        case .pick(let veil): hidePicked(veil, in: tab)
        case .shape(let veil): reshapePicked(veil, in: tab)
        case .pickEnd:
            guard picking === tab else { return }
            veiling = false
            picking = nil
        case .pickTrouble(let reason): announce("Couldn't hide that — \(reason)")
        case .field(let spot, let passwords, let name, let wide, let code, let fill):
            hang(from: tab, spot, passwords: passwords, name: name, wide: wide, code: code, fill: fill)
        case .codeFocus(let frame, let field): updateCodeFocus(in: tab, frame: frame, field: field)
        case .credentials(let offer): consider(offer, from: tab)
        case .card(let host, let fields): cardSent(from: tab, site: host, fields)
        }
    }
}
