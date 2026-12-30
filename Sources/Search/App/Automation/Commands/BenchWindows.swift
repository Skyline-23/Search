import AppKit
import Combine
import SwiftUI
import WebKit

extension Bench.Invocation {
    func window(in browser: Browser) {
        let answer = channel.send
        // The browser's window, when a probe started hidden came up
        // without one: the Window menu's own item for it.
        guard Store.testing else { answer(["error": "window only works on a --test run"]); return }
        if (browser.window ?? browser.windows.frontWindow)?.contentView != nil, NSApp.windows.contains(where: { $0 === (browser.window ?? browser.windows.frontWindow) }) {
            answer(["window": "there"])
            return
        }
        let items = NSApp.mainMenu?.items.first { $0.submenu?.title == "Window" }?.submenu?.items ?? []
        guard let item = items.first(where: { $0.title == "Search" }), let action = item.action else {
            answer(["error": "no Search item in the Window menu", "items": items.map(\.title)])
            return
        }
        NSApp.sendAction(action, to: item.target, from: item)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            answer(["window": NSApp.windows.map { "\(type(of: $0))" }, "hidden": NSApp.isHidden])
        }
    }

    func site(in browser: Browser) {
        let answer = channel.send
        // The site card for the tab on screen, or one step in on its
        // connection, drawn off screen (see SiteCard.swift).
        guard Store.testing else { answer(["error": "site only works on a --test run — it would picture your tab"]); return }
        guard let path = request["path"] as? String else { answer(["error": "site needs a path"]); return }
        guard let tab = browser.active, !tab.isBlank else { answer(["error": "no page on screen"]); return }
        let deeper = request["security"] as? Bool == true
        // On the ground: off screen there is no glass to stand on.
        let host = NSHostingView(rootView: AnyView(SiteCard(browser: browser, tab: tab, deeper: deeper).fixedSize().background(Palette.ground)))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSApp.effectiveAppearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
            host.cacheDisplay(in: host.bounds, to: picture)
            do {
                try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                answer(["saved": path])
            } catch { answer(["error": error.localizedDescription]) }
            window.contentView = nil
        }
    }

    func welcome(in browser: Browser) {
        let answer = channel.send
        // The welcome (Welcome.swift): whether it's up, and how many have
        // been made since launch, none unless it's shown. With `path`,
        // one page (`page`) drawn apart from the window, light or `dark`,
        // at `width` × `height`.
        guard let path = request["path"] as? String else {
            answer(["welcome": browser.welcoming, "shown": browser.windows.welcomeAppearances]); return
        }
        let width = (request["width"] as? NSNumber)?.doubleValue ?? 900
        let height = (request["height"] as? NSNumber)?.doubleValue ?? 640
        let host = NSHostingView(rootView: WelcomePanel(browser: browser, prefs: browser.prefs,
                                                        startPage: request["page"] as? Int ?? 0))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: request["dark"] as? Bool == true ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Once the page has slid in from the first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            defer { window.contentView = nil }
            guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
            host.cacheDisplay(in: host.bounds, to: picture)
            do {
                try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                answer(["saved": path, "size": [Int(host.bounds.width), Int(host.bounds.height)], "shown": browser.windows.welcomeAppearances])
            } catch { answer(["error": error.localizedDescription]) }
        }
    }

    func interface(in browser: Browser) {
        let answer = channel.send
        // Open or close the app's own panels, to reproduce what a person
        // did without a person.
        if let on = request["settings"] as? Bool { browser.tuning = on }
        if let on = request["passwords"] as? Bool, Store.testing { browser.managing = on }
        if let on = request["welcome"] as? Bool { browser.welcoming = on }
        if let on = request["history"] as? Bool { browser.recalling = on }
        if let on = request["downloads"] as? Bool { browser.hoarding = on }
        if let on = request["archive"] as? Bool { browser.archiving = on }
        if let on = request["bookmarks"] as? Bool { browser.bookmarking = on }
        // The Bring things over sheet: on, off, on at a browser by name,
        // or on for the extensions alone, as Settings › Extensions opens it.
        if let text = request["import"] as? String {
            browser.bringingExtensions = text == "extensions"
            browser.bringingIn = ["off", "false", "0", "no"].contains(text) ? nil
                : ["on", "true", "1", "yes", "extensions"].contains(text) ? "" : text
        }
        // Search's own pages (InternalPages.swift): one shown by its
        // address as a link would open it, one reached from the page in
        // front as its own buttons do, and an address typed on the tab
        // in front.
        if let text = request["show"] as? String, let url = URL(string: text) { _ = browser.open(url, foreground: true) }
        if let text = request["lead"] as? String, let kind = InternalPage.Kind(rawValue: text) { browser.lead(to: InternalPage(kind)) }
        if let text = request["go"] as? String, let url = URL(string: text) { browser.active?.go(to: url) }
        if let on = request["hidden"] as? Bool { browser.reviewing = on }
        // Hide Elements, on or off, as ⇧⌘H turns it (Browser.toggleHiding).
        if let on = request["hiding"] as? Bool, on != browser.veiling { browser.toggleHiding() }
        // Hidden on This Site's rows, as the pointer and the buttons use
        // them: resting on a row (and leaving), Restore, Restore all.
        if let selector = request["hiddenPeek"] as? String, let veil = browser.hereVeils.first(where: { $0.selector == selector }) {
            browser.peek(veil)
        }
        if request["hiddenLeave"] as? Bool == true { browser.stopPeeking() }
        if let selector = request["hiddenRestore"] as? String, let veil = browser.hereVeils.first(where: { $0.selector == selector }) {
            browser.restore(veil)
        }
        if request["hiddenRestoreAll"] as? Bool == true { browser.restoreAll() }
        if let look = (request["look"] as? String).flatMap(Look.init) { browser.prefs.look = look }
        if let side = request["side"] as? String {
            guard let position = SidebarPosition(rawValue: side) else {
                answer(["error": "side needs left or right"])
                return
            }
            browser.prefs.sidePosition = position
        }
        if let mode = (request["pages120"] as? String).flatMap(FastPages.init) { browser.prefs.fastPages = mode }
        if let on = request["dusk"] as? Bool { browser.prefs.darkensPages = on }
        if let on = request["captures"] as? Bool { browser.prefs.capturesPages = on }
        if let zoom = request["pageZoom"] as? Double { browser.prefs.pageZoom = zoom }
        if let on = request["sidebar"] as? Bool { browser.prefs.sidebar = on }
        // Swipe between pages, standing in for the Mac's own setting.
        if let on = request["swipepages"] as? Bool, Store.testing { browser.pageServices.swipe.testing = on }
        // Ask.sure answered without a sheet: yes or no to every question
        // from now on, until "ask".
        if let yes = request["confirm"] as? Bool, Store.testing {
            browser.windows.questions.testing = yes
            browser.windows.passwordProtection.probe?.answer = yes
        }
        // "ask": the real question again, as a person gets it.
        if request["confirm"] as? String == "ask" {
            browser.windows.questions.testing = nil
            browser.windows.passwordProtection.probe?.answer = nil
        }
        if let on = request["spaces"] as? Bool { browser.prefs.usesSpaces = on }
        if let on = request["spacesOnCommand"] as? Bool { browser.prefs.spacesOnCommand = on }
        if let on = request["groups"] as? Bool, Store.testing { browser.prefs.usesTabGroups = on }
        if let on = request["sharedpins"] as? Bool { browser.prefs.sharesPins = on }
        if let on = request["hides"] as? Bool { browser.prefs.sideHides = on }
        if let on = request["cards"] as? Bool { browser.prefs.cards = on }
        if let on = request["glass"] as? Bool, Store.testing { browser.prefs.glass = on }
        if let on = request["shield"] as? Bool, Store.testing { browser.prefs.shielded = on }
        if let on = request["address"] as? Bool { browser.prefs.showsAddress = on }
        // Settings › Videos wait for a click, moved as its switch moves it.
        if let on = request["waits"] as? Bool, Store.testing { browser.prefs.waitsForPlay = on }
        // Settings › Auto-play's Allow All, moved as the menu moves it.
        if let on = request["playsound"] as? Bool, Store.testing { browser.prefs.playsSound = on }
        // Settings › Privacy's two switches (see Privacy.swift).
        if let on = request["gpc"] as? Bool, Store.testing { browser.prefs.sendsPrivacySignal = on }
        if let on = request["clickids"] as? Bool, Store.testing { browser.prefs.removesClickIDs = on }
        if let on = request["folded"] as? Bool { browser.folded = on }
        // The window's own full screen as the chrome sees it, without
        // the window going there: a test run never takes the screen.
        if let on = request["fullscreen"] as? Bool, Store.testing { browser.fullScreen = on }
        // What macOS's menu bar brought down takes of the window's top in
        // full screen, as the window would say it (FullScreenReveal),
        // set without the window going there.
        if let inset = request["reveal"] as? Double, Store.testing { browser.revealInset = CGFloat(inset) }
        if let on = request["peek"] as? Bool { browser.peeking = on }
        // Settings › Keyboard & Mouse › Peek stays with its tab, moved as
        // its switch moves it.
        if let on = request["peekstays"] as? Bool { browser.prefs.peekStays = on }
        // A peek at a link (Peek.swift): its two buttons.
        if let what = request["peeklink"] as? String {
            if what == "keep" { browser.keepPeek() }
            else if what == "beside" { browser.keepPeek(beside: true) }
            else { browser.closePeek() }
        }
        // The address of the tab on screen being edited in the tab, with
        // this typed, and that edit let go of by a click elsewhere.
        if let text = request["edittab"] as? String, let tab = browser.active {
            browser.beginTabEdit(tab)
            browser.tabDraft = text
        }
        // Every group heading measured this much narrower than it is
        // drawn, as another macOS's fonts can make it (TabBar.measures).
        if let short = request["headingShortfall"] as? Double, Store.testing { browser.tabText.testShortfall = CGFloat(short) }
        // The tab on screen clicked again: its address opened, as typed
        // into nothing yet, the site card under it.
        if request["opentab"] as? Bool == true, let tab = browser.active { browser.beginTabEdit(tab) }
        // The tab on screen clicked as its row hears it: `clicktab`, the
        // click's count, 2 for a double-click's second.
        if let clicks = request["clicktab"] as? Int, let tab = browser.active { browser.clickedTabOnScreen(tab, clicks: clicks) }
        // The address kept in sight clicked: its field, in place, as
        // AddressLine's own click opens it.
        if request["inline"] as? Bool == true, !browser.editing { browser.edit(inAddressLine: true) }
        // The tab's menu › Site Information… on the tab on screen.
        // `siteinfoid`: on that tab (a pin, say), as its own menu does.
        if request["siteinfo"] as? Bool == true,
           let tab = (request["siteinfoid"] as? String).flatMap({ id in browser.tabs.first { $0.id.uuidString.lowercased().hasPrefix(id.lowercased()) } }) ?? browser.active {
            if Browser.offersSiteInformation(tab) { browser.showSiteInformation(tab) }
            else { answer(["error": "Site Information… isn't offered for that tab"]); return }
        }
        // The card's Block Ads and Trackers line, switched as a click on
        // its switch does: the setting for the site, the page reloaded.
        if let on = request["cardblocker"] as? Bool, let tab = browser.popovers.siteCard.shownTab(in: browser),
           let host = SiteCard.blockerHost(tab, browser) {
            browser.pageServices.loading.shield.pause(host, !on)
            tab.reload()
        }
        // Rename, as the tab's right-click menu and Tabs › Rename Tab begin it.
        if request["renametab"] as? Bool == true, let tab = browser.active { browser.beginTabRename(tab) }
        if request["finishedit"] as? Bool == true { browser.finishTabEdit() }
        if #available(macOS 15.4, *), let on = request["extensions"] as? Bool { browser.extensionOwner.menuOpen = on }
        // Settings › Privacy › Clear › Cache, answered once every store
        // of the profile has let go of it.
        if request["clearcache"] as? Bool == true {
            channel.keep(browser.clearCache().sink { [weak channel] in channel?.send(["ok": true]) })
            return
        }
        // History › Clear…'s other two lines, Cookies and sign-ins
        // answered once every store of the profile is emptied.
        if request["clearhistory"] as? Bool == true { browser.clearHistory() }
        if request["clearsites"] as? Bool == true {
            channel.keep(browser.clearSites().sink { [weak channel] in channel?.send(["ok": true]) })
            return
        }
        answer(["ok": true])
    }

    func sidePanel(in browser: Browser) {
        let answer = channel.send
        // The side panel (SidePanel.swift): what is in it, and, in a test
        // run, JavaScript in its extension page, or closing it.
        let web = browser.pageServices.panels.web(in: browser)
        var content: [String: Any] = ["kind": "none"]
        switch browser.sidePanel {
        case .page(let id, let url, let tab): content = ["kind": "page", "extension": id, "url": url.absoluteString, "tab": tab.map { $0.uuidString } ?? ""]
        case .site(let url, let space): content = ["kind": "site", "url": url.absoluteString, "space": space.uuidString,
                                                   "store": web.map { $0.configuration.websiteDataStore.isPersistent } ?? false,
                                                   "sameStore": web.map { $0.configuration.websiteDataStore === browser.directory.store(for: browser.spaceID) } ?? false,
                                                   "profileStore": web.map { page in browser.directory.stores(of: browser.profileID).contains { $0 === page.configuration.websiteDataStore } } ?? false,
                                                   "inspectable": web.map { if #available(macOS 13.3, *) { return $0.isInspectable } else { return false } } ?? false,
                                                   "developerExtras": web.flatMap { $0.configuration.preferences.value(forKey: "developerExtrasEnabled") as? Bool } ?? false]
            .merging(browser.pageServices.panels.siteReport(in: browser)) { a, _ in a }
        case .downloads: content = ["kind": "downloads"]
        case nil: break
        }
        // Where the panel's page and every page sit in the window, from
        // its top-left corner, in points: [x, y, width, height].
        func spot(_ view: NSView?) -> [Int] {
            guard let view, let window = view.window else { return [] }
            let r = view.convert(view.bounds, to: nil)
            return [Int(r.minX), Int(window.frame.height - r.maxY), Int(r.width), Int(r.height)]
        }
        func webs(in view: NSView?) -> [WKWebView] {
            guard let view else { return [] }
            if let web = view as? WKWebView { return [web] }
            return view.subviews.flatMap(webs)
        }
        let all = webs(in: (browser.window ?? browser.windows.frontWindow)?.contentView)
        var state: [String: Any] = ["shown": browser.sidePanelShown, "held": browser.sidePanelHeld,
                                    "content": content, "width": Double(browser.prefs.sidePanelWidth),
                                    "page": web?.url?.absoluteString ?? "", "title": web?.title ?? "", "loading": web?.isLoading ?? false,
                                    "opensWindows": web?.configuration.preferences.javaScriptCanOpenWindowsAutomatically ?? false]
        state["frame"] = spot(web)
        state["pages"] = all.filter { $0 !== web }.map(spot)
        state["cards"] = browser.asCards
        state["kept"] = browser.pageServices.panels.keptSite(in: browser)?.url?.absoluteString ?? ""
        state["windowWidth"] = Int((browser.window ?? browser.windows.frontWindow)?.frame.width ?? 0)
        state["tabs"] = browser.tabs.count
        switch request["action"] as? String ?? "state" {
        case "eval":
            guard Store.testing else { answer(["error": "sidepanel eval only works on a --test run"]); return }
            guard let web, let js = request["js"] as? String else { answer(["error": "no panel page"]); return }
            web.evaluateJavaScript(js) { value, error in
                if let error { answer(["error": error.localizedDescription]) } else { answer(["value": Bench.plain(value)]) }
            }
        case "toggle":
            // View › Side Panel › Show Side Panel. Test runs only.
            guard Store.testing else { answer(["error": "sidepanel toggle only works on a --test run"]); return }
            browser.toggleSitePanel()
            answer(["shown": browser.sidePanelShown])
        case "touch":
            // A real click in the panel's page, as the event watcher
            // records one (browser.extensionOwner.touched). Test runs only.
            guard Store.testing else { answer(["error": "sidepanel touch only works on a --test run"]); return }
            if #available(macOS 15.4, *), case .page(let id, _, _) = browser.sidePanel { browser.extensionOwner.touched[browser.extensionOwner.scoped(id)] = Date() }
            answer(state)
        case "keep", "remove":
            // View › Side Panel's Keep This Page in Side Panel, or Remove
            // of yours in the panel now (#2681). Test runs only.
            guard Store.testing else { answer(["error": "sidepanel keep and remove only work on a --test run"]); return }
            if request["action"] as? String == "keep" { browser.keepInPanel() }
            else if let mine = browser.panelOwnSite { browser.removeFromPanel(mine) }
            answer(["own": browser.prefs.panelOwnSites.map { ["name": $0.name, "url": $0.url.absoluteString] },
                    "canKeep": browser.canKeepInPanel, "removable": browser.panelOwnSite?.name ?? ""])
        case "close":
            guard Store.testing else { answer(["error": "sidepanel close only works on a --test run"]); return }
            browser.closeSidePanel()
            answer(["shown": browser.sidePanelShown])
        case "site":
            // A website into the panel, as View › Side Panel puts one
            // there (or the tab's menu, with "tab"). Test runs only.
            guard Store.testing else { answer(["error": "sidepanel site only works on a --test run"]); return }
            if let id = request["tab"] as? String, let tab = browser.tabs.first(where: { $0.id.uuidString.lowercased().hasPrefix(id.lowercased()) }) {
                browser.openInSidePanel(tab)
            } else if let url = (request["url"] as? String).flatMap(URL.init(string:)) {
                browser.showSiteInPanel(url)
            }
            answer(["shown": browser.sidePanelShown])
        case "crash":
            // The panel's website told its process is gone, as WebKit
            // tells a crash. Test runs only.
            guard Store.testing else { answer(["error": "sidepanel crash only works on a --test run"]); return }
            browser.pageServices.panels.siteCrashed(in: browser)
            answer(browser.pageServices.panels.siteReport(in: browser))
        case "totab":
            guard Store.testing else { answer(["error": "sidepanel totab only works on a --test run"]); return }
            browser.sitePanelToTab()
            answer(["shown": browser.sidePanelShown, "tabs": browser.tabs.count])
        default:
            answer(state)
        }
    }

    func siteStyle(in browser: Browser) {
        let answer = channel.send
        // A site's own style written as the editor writes it (see
        // SiteStyles.swift), and what the store then holds. Test runs
        // only: it writes styles.json.
        guard Store.testing else { answer(["error": "sitestyle only works on a --test run"]); return }
        guard let host = request["host"] as? String else { answer(["error": "sitestyle needs host"]); return }
        if let on = request["on"] as? Bool { browser.prefs.sitesStyles = on }
        if let css = request["css"] as? String { browser.pageServices.display.styles.set(css, on: host) }
        // "pull": [DX, DY], the editor's corner dragged that far, as its
        // grip does it; kept as letting go keeps it.
        if let pull = request["pull"] as? [Double], pull.count == 2 {
            StylePanel.keep(StylePanel.pulled(StylePanel.kept(in: browser.defaults), by: CGSize(width: pull[0], height: pull[1]),
                                              room: browser.window?.contentView?.bounds.size), in: browser.defaults)
        }
        let size = StylePanel.kept(in: browser.defaults)
        answer(["on": browser.pageServices.display.styles.on, "css": browser.pageServices.display.styles.css(on: host) ?? "",
                "written": browser.pageServices.display.styles.written(on: host), "editing": browser.styling ?? "",
                "size": [Double(size.width), Double(size.height)],
                "least": [Double(StylePanel.least.width), Double(StylePanel.least.height)]])
    }
}
