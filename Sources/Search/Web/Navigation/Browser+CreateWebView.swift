import SwiftUI
import WebKit

extension Browser: WKUIDelegate {
    /// A link that asks for a new window gets a new tab. The configuration
    /// WebKit hands over has to be the one the new view is built with, or the
    /// opener and the opened can't talk to each other.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let opener = popupTab(for: webView) else { return nil }
        // Google Meet's own little window, which its page asked for just
        // now, on a click or Search's tab switch: a floating panel, not a
        // tab (see MeetPiP.swift).
        switch MeetPiP.take(for: opener, from: webView, action: action, features: windowFeatures,
                            configuration: configuration, browser: self) {
        case .open(let pip): return pip
        case .refuse: return nil
        case .pass: break
        }
        let clicked = opener.popupGesture.take(origin: PopupGesture.origin(action.sourceFrame), mainFrame: action.sourceFrame.isMainFrame)
        if !clicked {
            // A second window for a click that already had its one: the
            // duplicate one click must not make, said nowhere.
            if opener.popupGesture.spent() { return nil }
            // No click just before: refused, and the tab says so (see
            // BlockedPopups.swift), unless you allowed pop-ups from this site
            // and it is the site's own page or frame asking.
            guard popupsAllowed(opener, from: action.sourceFrame, top: opener.committed ?? webView.url) else {
                opener.noteBlocked(action.request.url)
                return nil
            }
        }
        let from = opener.id
        // The link menu's Open Link in New Tab, asked for in the last second.
        // Read once: reading it takes it.
        // A window the page opens for a press of the middle button, as Google
        // Drive's folders do, goes behind too, as a middle-clicked link's tab
        // does and as Chrome puts it; ⇧ as well brings it forward (#1243).
        // So does one for a press with ⌘ held — a palette's ⌘↵, a
        // row's ⌘-click — as a ⌘-clicked link's does (#1888).
        // WebKit hands these over with no modifier flags; the press said.
        let behind = (webView as? PageView)?.takeBehind() == true
            || (clicked && opener.popupGesture.behind && !action.modifierFlags.contains(.shift))
        // Its Open Link in Split View, the same way.
        let beside = (webView as? PageView)?.takeBeside() == true
        // Its Open Link in Private Tab: not this configuration, which holds
        // the opener's store, but a private tab of its own, as the bookmarks
        // bar's Open in Private Tab makes one. No opener: nothing of this
        // page's reaches it.
        if (webView as? PageView)?.takePrivate() == true {
            if let url = action.request.url {
                DispatchQueue.main.async { [weak self] in self?.openShy(url) }
            }
            return nil
        }
        let popup = windowFeatures.width != nil || windowFeatures.height != nil
            || windowFeatures.toolbarsVisibility?.boolValue == false
        // A pop-under: a tab for another site, opened by a press of the
        // mouse that wasn't on a link to it (see PopUnders.swift). Not for
        // a link menu's choice, nor a page you allowed pop-ups from, nor
        // where the blocker is off.
        if clicked, PopUnders.on(for: opener.committed ?? webView.url, shield: opener.services.loading.shield), !behind, !beside, opener.popupGesture.pointer,
           PopUnders.refuses(target: action.request.url, page: opener.committed ?? webView.url,
                             frameScheme: action.sourceFrame.securityOrigin.protocol,
                             frameHost: action.sourceFrame.securityOrigin.host,
                             link: opener.popupGesture.link, sized: popup),
           !popupsAllowed(opener, from: action.sourceFrame, top: opener.committed ?? webView.url) {
            opener.noteBlocked(action.request.url)
            return nil
        }
        // A link clicked open in a new tab, to a site Settings sends to
        // another space: there instead, without its opener, which is in
        // another space's store anyway (see SpaceRoutes.swift). A window
        // the page opens from a script, or sizes, keeps its opener here.
        if clicked, !beside, !popup, action.navigationType == .linkActivated,
           (action.request.httpMethod ?? "GET").uppercased() == "GET",
           let url = action.request.url, sendToSpace(url, from: opener) {
            return nil
        }
        // The link menu's Open Link in New Tab or Split View on a small
        // window's page: a tab in the space chosen for that window, as a
        // ⌘-click's (see openClicked). Its other new windows are small
        // windows, below.
        if behind || beside, let url = action.request.url, sendToChosenSpace(url, from: opener) {
            return nil
        }
        // WebKit's copy of the opener's configuration still holds the
        // opener's user content controller — its scripts and its message
        // handlers. Shared, the new tab claimed the opener's handlers as its
        // own, and closing or sleeping it took them off the opener's page:
        // right-click on a picture on X, after following a link out of it,
        // did nothing at all. Each tab gets a controller of its own.
        configuration.userContentController = WKUserContentController()
        // The opener's copy is what its view was made with, maybe before
        // Settings › Videos wait for a click last moved.
        configuration.mediaTypesRequiringUserActionForPlayback = pageServices.configuration.playback
        // A coding agent's page opening another: a tab of the agent's own,
        // at the end of the row and behind, never one of yours or a window
        // in front of what you are looking at.
        if opener.agent {
            let tab = Tab(services: pageServices, bench: true, configuration: configuration)
            tab.agent = true
            tab.opener = from
            if clicked { opener.popupGesture.opened(tab.id) }
            prepare(tab)
            tabs.append(tab)
            if let url = action.request.url { tab.setAddressOptimistically(url) }
            automation.agents.adopted(tab, from: opener)
            return tab.web
        }
        // A new window the peek in front asks for on a click — a
        // target="_blank" link, or window.open from the click — opens as
        // another peek over it, rather than a tab the peek would cover
        // (see showPeek). Only the peek in front, and only on a plain click:
        // a modified click or the link menu's Open Link in New Tab asks for
        // a tab and goes on below, and a window the page sizes or opens by
        // itself does too.
        if clicked, !behind, !beside, !popup, peekInFront, opener === peekTab,
           [.linkActivated, .other].contains(action.navigationType),
           action.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           !opener.popupGesture.held,
           let url = action.request.url, Browser.peekable(url) {
            let page = peekWindow(configuration, from: opener, going: url)
            opener.popupGesture.opened(page.id)
            return page.web
        }
        // A new window a pin's page asked for on a click — a target="_blank"
        // link, or window.open from the click, as Gmail's links and many
        // sites' do, often by way of a redirect on their own site — opens in
        // the peek rather than the row (see peekWindow). Only on a click:
        // a window the page opens by itself, even from a site allowed
        // pop-ups, takes the tab path as before. A window sized by the page,
        // "Sign in with…", is left alone, as is a modified click, and so is
        // anything that isn't a web page (about:blank, data:, blob:).
        // With Links from pinned tabs open in a new tab on, never: it goes
        // on to the tab below, as X's links out of a pin now do (pinWay).
        if clicked, !behind, !beside, !popup, !peekInFront, opener.pin != nil,
           [.linkActivated, .other].contains(action.navigationType),
           action.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           !opener.popupGesture.held, // a ⌘ or ⇧ press, whose flags WebKit drops (#1888)
           let url = action.request.url,
           Browser.pinWay(url, from: nil, newWindow: true,
                          pinsPeek: prefs.pinsPeek, linksNewTab: prefs.pinLinksOpenTabs) == .peek {
            let page = peekWindow(configuration, from: opener, going: url)
            opener.popupGesture.opened(page.id)
            return page.web
        }
        // A plain click on a target="_blank" link in a small window's page:
        // on in the same small window, as its own links go, not another
        // small window a step down from it — a few clicks made a stack of
        // them (#1041 made these small windows rather than tabs). Back
        // returns to the page it came from. A window the page opens from a
        // script, or sizes, or a modified click, still gets one of its own
        // below: it may need its opener, as a sign-in does.
        if clicked, !behind, !beside, !popup, action.navigationType == .linkActivated,
           action.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           !opener.popupGesture.held,
           (action.request.httpMethod ?? "GET").uppercased() == "GET",
           let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           windows.littleWindows.holding(opener.id) != nil {
            DispatchQueue.main.async { opener.go(to: url) }
            return nil
        }
        let tab = Tab(services: pageServices, shy: opener.shy, configuration: configuration)
        tab.popup = popup
        tab.opener = from
        if clicked { opener.popupGesture.opened(tab.id) }
        // A small window's page opening another (X's links out, by way of
        // t.co): a small window of its own, a step down from this one, not a
        // tab in the browser's window, which came forward over it (#1041).
        // A window the page sizes still opens as Settings says below.
        if !behind, !beside, !(prefs.popupWindows && (windowFeatures.width != nil || windowFeatures.height != nil)),
           let little = windows.littleWindows.holding(opener.id) {
            prepare(tab)
            if let url = action.request.url { tab.setAddressOptimistically(url) }
            // With the opener's sign-ins, so kept in the opener's space.
            windows.littleWindows.show(tab, for: self, space: little.chosenSpace)
            return tab.web
        }
        if prefs.popupWindows, windowFeatures.width != nil || windowFeatures.height != nil {
            let sourceSpace = parked.first { $0.value.tabs.contains { $0 === opener } }?.key ?? spaceID
            let popup = windows.makeWindow(record: WindowRecord(space: sourceSpace), websitePopup: true)
            popup.prepare(tab)
            popup.tabs = [tab]
            popup.activeID = tab.id
            if let url = action.request.url { tab.setAddressOptimistically(url) }
            let screen = (webView.window?.screen ?? NSScreen.main)?.visibleFrame
            let frame = screen.map { Browsers.popupFrame(width: windowFeatures.width?.doubleValue,
                                                        height: windowFeatures.height?.doubleValue, on: $0) }
            windows.open(popup, frame: frame)
            return tab.web
        }
        // The link menu's Open Link in New Tab: behind this tab, where a
        // ⌘-click's goes (see open(_:foreground:)).
        let destination = tabDestination
        destination.prepare(tab)
        if behind || beside {
            if prefs.usesTabGroups, !tab.shy, !tab.bench { tab.groupID = opener.groupID }
            destination.tabs.insert(tab, at: destination.placeForLink(from: opener))
            destination.noteLink(tab, from: opener)
            // Open Link in Split View: beside the page it came from, the two
            // as a pair, with the keys, as a peek kept beside is. Paired while
            // it is still blank, so the pair wakes nothing WebKit is about to
            // load into it. A pair that can't be made, or a link out of a
            // site's own pop-up window, whose tab opens in another window,
            // leaves it behind.
            if beside, destination === self { pair(tab, with: opener, onLeft: false) }
        } else if clicked, destination === self, frontLinksBeside {
            // Settings › Tabs › Links opened in front go beside their page:
            // where a ⌘-click's goes, after the ones the page already opened,
            // in click order, its group and its pair kept. A window the page
            // opens with no click goes to the end, as before.
            if let run = linkRun { runBeforeScript = (tab.id, run) }
            if prefs.usesTabGroups, !tab.shy, !tab.bench { tab.groupID = opener.groupID }
            tabs.insert(tab, at: placeForLink(from: opener))
            noteLink(tab, from: opener)
            activeID = tab.id
            editing = false
        } else {
            // From a grouped tab it joins the group, as a link opened behind
            // does: Settings says a link from a group stays in it, and it
            // landed outside, at the end of the row. Still where a page
            // opened in front goes, only inside the group — arrangeGroupedTabs
            // keeps the row in group order, so the end of the row is the end
            // of the group.
            if prefs.usesTabGroups, !tab.shy, !tab.bench, destination === self, let group = group(of: opener) {
                tab.groupID = group
                if let index = tabGroups.firstIndex(where: { $0.id == group }), tabGroups[index].collapsed {
                    tabGroups[index].collapsed = false
                }
            }
            destination.tabs.insert(tab, at: destination.placeForFront())
            if clicked, let run = destination.linkRun { destination.runBeforeScript = (tab.id, run) }
            destination.activeID = tab.id
            destination.editing = false
        }
        // Returning the view is what makes it the target. WebKit loads the
        // request into it itself when the action carries one.
        if let url = action.request.url { tab.setAddressOptimistically(url) }
        return tab.web
    }

    /// A link clicked open in a tab by Search itself (⌘-click, the middle
    /// button): one click, one tab. When the page's own script already
    /// opened a window for that click, it is the tab — put where the click
    /// asked, behind unless ⇧ was held — and no second one opens. Otherwise
    /// the click is spent, and a window.open after it gets nothing.
    /// A middle click on a link, with Peek at a link set to Middle-click:
    /// a peek over the page, as the chosen modified click gives one, from a
    /// tab in the row or the peek in front. ⇧ with it keeps opening a tab
    /// in front. False when it isn't a peek's, for the tab path to take it.
    func middlePeeks(_ url: URL, from tab: Tab, front: Bool) -> Bool {
        guard prefs.peeksLinks, prefs.peekClick == .middle, !front, Self.peekable(url),
              tabs.contains(where: { $0 === tab }) || isFrontPeek(tab),
              tab === peekTab || !peekInFront else { return false }
        peek(url, from: tab)
        return true
    }

    func openClicked(_ url: URL, click: Tab.LinkClick, from source: Tab?, view: WKWebView?) {
        let foreground = click == .shiftCommand
        let opener = view.flatMap { popupTab(for: $0) }
        if let made = opener?.popupGesture.claim(),
           let tab = windows.all.lazy.flatMap(\.tabs).first(where: { $0.id == made }) {
            let run = runBeforeScript?.tab == made ? runBeforeScript?.run : nil
            runBeforeScript = nil
            if !foreground, activeID == tab.id, let source, tabs.contains(where: { $0.id == source.id }) {
                activeID = source.id
            }
            // The script's tab went where a page opened in front goes; it is
            // the ⌘-click's, so it goes where the ⌘-click's would have.
            if let source, tabs.contains(where: { $0.id == source.id }), source.id != tab.id,
               split(for: tab) == nil, let at = tabs.firstIndex(where: { $0.id == tab.id }) {
                if frontLinksBeside {
                    // It already went beside the page as a click's, and
                    // counted in the run: the run as it was before it.
                    linkRun = run?.opener == source.id ? run : nil
                } else if !foreground, run?.opener == source.id {
                    linkRun = run
                }
                tabs.remove(at: at)
                if prefs.usesTabGroups, !tab.shy, !tab.bench { tab.groupID = source.groupID }
                tabs.insert(tab, at: placeForLink(from: source))
                if !foreground || frontLinksBeside { noteLink(tab, from: source) }
                if click != .middle { groupCommandLink(tab, from: source) }
            }
            sayOpenedBehind(foreground)
            return
        }
        // To a site Settings sends to another space: there, in front.
        if sendToSpace(url, from: source) { return }
        // From a small window's page, to the space chosen for it.
        if sendToChosenSpace(url, from: source) { return }
        let tab = open(url, foreground: foreground, from: source, mayWait: true, link: true)
        if click != .middle { groupCommandLink(tab, from: source) }
        sayOpenedBehind(foreground)
    }

    /// Only the first link needs a group. Wait for both tabs to be here:
    /// a space rule can send the link elsewhere and a peek has no row.
    private func groupCommandLink(_ link: Tab, from source: Tab?) {
        guard prefs.groupsCommandLinks, prefs.usesTabGroups, let source,
              source.groupID == nil, source.pin == nil, !source.shy, !source.bench,
              link.groupID == nil, link.pin == nil, !link.shy, !link.bench,
              tabs.contains(where: { $0 === source }), tabs.contains(where: { $0 === link }) else { return }
        let name = source.pageAddress?.host().map(Address.withoutWWW) ?? "Group \(tabGroups.count + 1)"
        let group = TabGroup(id: UUID(), name: name, collapsed: false)
        tabGroups.append(group)
        // One move puts the row back in order and takes the whole split.
        link.groupID = group.id
        move(source, toGroup: group.id)
    }

    /// With the column folded away, a link opened behind the page had
    /// nothing on screen to show for it, and the click looked like it had
    /// done nothing (#1773): the window's line says so, as Arc's does. With
    /// the column or the strip out, its new row is the sign; in a small
    /// window the tab goes to another window, which says nothing here.
    /// A click on the line goes to the tab, as Arc's does (#1897).
    func sayOpenedBehind(_ foreground: Bool) {
        guard !foreground, folded, !isPopup, prefs.saysOpenedBehind else { return }
        announce("Opened in a new tab", tab: openedBehindLast.flatMap { id in tabs.contains { $0.id == id } ? id : nil })
    }

    /// The line's tab, from a click on the line; the line goes with it.
    func goToAnnouncedTab() {
        guard let id = announcedTab, let tab = tabs.first(where: { $0.id == id }) else { return }
        hush?.cancel()
        withAnimation(lineMotion) {
            announcement = nil
            announcedFile = nil
            announcedTab = nil
            announcedSymbol = nil
        }
        select(tab)
    }
}
