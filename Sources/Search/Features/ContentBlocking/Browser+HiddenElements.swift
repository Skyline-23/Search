import Foundation

extension Browser {
    var hereHost: String? { curtain.host(of: active?.address) }
    var hereVeils: [Veil] { curtain.veils(on: hereHost) }

    /// View › Edit Site Style…. Not from a private tab, which writes nothing
    /// down; a style written elsewhere is still worn there, as hidden
    /// elements are.
    func editSiteStyle() {
        guard styling == nil else { styling = nil; return }
        guard prefs.sitesStyles, let tab = active, tab.isWeb else { return }
        guard !tab.shy else { return announce("Not in a private tab") }
        guard let host = SiteStyles.host(of: tab.address) else { return }
        if veiling { stopHiding() }
        reviewing = false
        styling = host
    }

    /// A site's style as it now stands, into the next page and the page up
    /// now of every tab on that site; `host` nil, every tab.
    func restyle(_ host: String?) {
        if !pageServices.display.styles.on, styling != nil { styling = nil }
        for tab in tabs + parkedTabs + allPeekPages {
            let here = SiteStyles.host(of: tab.pageAddress)
            guard host == nil || here == host else { continue }
            tab.arm(hiding: curtain.css(on: curtain.host(of: tab.address)))
            guard let page = tab.built else { continue }
            let css = pageServices.display.styles.css(on: here)
            page.callInSearch(SiteStyles.live, arguments: ["css": css ?? ""])
            pageServices.display.styles.handFonts(for: here, to: page)
        }
    }

    /// ⌘⇧H. Point at anything on the page and it goes, for good, on this site.
    func toggleHiding() {
        if veiling { return stopHiding() }
        guard let tab = active, tab.isWeb else { return }
        if snapping { stopSnapping() }
        reviewing = false
        veiling = true
        picking = tab
        tab.startPicking(shaping: prefs.hidingShapes)
        // The keyboard to the page, for ↑ and ↓ (see Veiling.picker): left
        // in the address field or the column, they would never reach it.
        if let web = tab.built, let window = web.window, window.firstResponder !== web {
            window.makeFirstResponder(web)
        }
    }

    func stopHiding() {
        veiling = false
        picking?.stopPicking()
        picking = nil
    }

    /// Said when the page keeps what you picked on screen whatever its
    /// stylesheet says. ↑ is usually the way past it: the thing around it.
    static let keptOnScreen = "The page keeps that on screen — try ↑ for what's around it"

    /// ⌘Z, while pointing: the last thing you took off comes back.
    func undoHiding() {
        if let tab = active, tab.shy {
            guard tab.passingVeils.popLast() != nil else { return }
            tab.applyVeils(curtain.css(on: hereHost) + tab.passingCSS)
            announce("It's back")
            return
        }
        guard let host = hereHost, let back = curtain.undo(on: host) else { return }
        redress()
        announce("\(back.label) is back")
    }

    /// The pointer resting on a row in the list brings that one thing back,
    /// outlined, and scrolls the page to it.
    func peek(_ veil: Veil) {
        guard let tab = active else { return }
        tab.peek(veil.target, keeping: curtain.css(on: hereHost, without: veil.selector))
    }

    func stopPeeking() {
        active?.unpeek(curtain.css(on: hereHost))
    }

    func restore(_ veil: Veil) {
        guard let host = hereHost else { return }
        curtain.restore(veil, on: host)
        redress()
    }

    func restoreAll() {
        guard let host = hereHost else { return }
        curtain.restoreAll(on: host)
        redress()
        reviewing = false
        announce("Everything is back")
    }

    /// Both the page in front of you and the one that loads next time.
    private func redress() {
        guard let host = hereHost else { return }
        reveil(host)
    }

    /// A site's hidden things as they now stand, into every open page of
    /// it and the next page each loads: this window's tabs, other windows',
    /// a site's sized pop-up window, a small window's, a peek's. Only the
    /// page they were picked on took them, and the same site in a pop-up
    /// window kept showing them until it was reloaded (idea 1142). A private
    /// tab keeps what it took off for itself as well.
    func reveil(_ host: String) {
        let css = curtain.css(on: host)
        func dress(_ tab: Tab) {
            guard curtain.host(of: tab.address) == host else { return }
            tab.arm(hiding: css)
            guard tab.built != nil else { return }
            tab.applyVeils(css + tab.passingCSS)
        }
        for browser in windows.all {
            for tab in browser.tabs + browser.parkedTabs + browser.allPeekPages { dress(tab) }
        }
        for little in windows.littleWindows.all { dress(little.tab) }
    }
}
