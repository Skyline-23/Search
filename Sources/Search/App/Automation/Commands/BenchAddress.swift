import AppKit
import Combine
import EventDelivery
import SwiftUI
import WebKit

extension Bench.Invocation {
    func mail(in browser: Browser) {
        let answer = channel.send
        // Search's own Send Feedback, as its button sends it, and what
        // email links did (Webmail.swift). Only on a SEARCH_PROBE run:
        // with no webmail chosen it would open the Mac's mail app.
        guard Store.testing else { answer(["error": "mail only works on a --test run"]); return }
        if request["action"] as? String == "feedback" { Links.writeFeedback(in: browser.windows) }
        answer(["seen": browser.windows.linkProbe.mail, "webmail": browser.prefs.webmail.rawValue])
    }

    func keepPage(in browser: Browser, using draws: ViewDraws) {
        let answer = channel.send
        // The page on screen kept, or let go ("keep": false), on the
        // bookmarks alone, as the Bookmarks panel does it: nothing else
        // of the browser changes. Then the Bookmarks menu's items as it
        // would open, a moment later, and how many times the bookmarks
        // bar was built meanwhile. Test runs only: it writes the world's
        // bookmarks.
        guard Store.testing else { answer(["error": "keeppage is for test runs"]); return }
        guard let tab = browser.active, let url = tab.address else { answer(["error": "no page on screen"]); return }
        draws.bodies = [:]
        if request["keep"] as? Bool == false {
            if let kept = browser.bookmarks.bookmark(for: url) { browser.bookmarks.remove(kept.id) }
        } else {
            _ = browser.bookmarks.add(url, title: tab.title)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let menu = NSApp.mainMenu?.items.first { $0.title == "Bookmarks" }?.submenu
            if let menu { menu.delegate?.menuNeedsUpdate?(menu) }
            answer(["kept": browser.pageKept,
                    "items": menu?.items.prefix(2).map(\.title) ?? [],
                    "bar": draws.bodies["bar"] ?? 0])
        }
    }

    func suggest(in browser: Browser) {
        let answer = channel.send
        // The engine's suggestions under the field (EngineSuggest.swift):
        // the rows, how many questions went out, were let go of or were
        // too slow, and a row taken as a click takes it. Only on a
        // SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "suggest only works on a --test run"]); return }
        func kind(_ offer: Suggestion) -> String {
            switch offer.kind {
            case .suggested: "suggested"
            case .searched: "searched"
            case .search: "search"
            case .open: "open"
            case .visited: "visited"
            case .bookmark: "bookmark"
            case .known: "known"
            case .elsewhere: "elsewhere"
            case .command: "command"
            }
        }
        func state(_ extra: [String: Any] = [:]) -> [String: Any] {
            var out: [String: Any] = [
                "typed": browser.typed, "editing": browser.editing,
                "offers": browser.offers.map { [$0.key, kind($0), $0.url.absoluteString] },
                // The grey rest of an address the field would finish to.
                "ending": browser.ending ?? "",
                // ⌘K's line when it has no page to offer.
                "note": browser.switcherNote ?? "",
                "asked": browser.typing.suggester.asked, "cancelled": browser.typing.suggester.cancelled,
                "tooSlow": browser.typing.suggester.tooSlow,
                "on": browser.prefs.engineSuggests, "shy": browser.active?.shy ?? false,
                "address": browser.active?.address?.absoluteString ?? "",
                "pending": browser.active?.pending?.absoluteString ?? "",
                // The row Return takes, or -1 for what was typed.
                "picked": browser.picked ?? -1,
                // What the field shows: what was typed and its grey ending,
                // or the row walked to.
                "completed": browser.completed,
            ]
            out.merge(extra) { _, new in new }
            return out
        }
        if let on = request["on"] as? Bool { browser.prefs.engineSuggests = on }
        switch request["action"] as? String ?? "state" {
        case "edit":
            browser.edit(floating: request["floating"] as? Bool ?? false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let field = Bench.addressField(in: browser.window?.contentView)?.stringValue
                let copied = field.flatMap { text in
                    browser.copiedFieldAddress(text, selection: NSRange(location: 0, length: text.utf16.count))
                }
                answer(state(["field": field as Any? ?? NSNull(), "copied": copied as Any? ?? NSNull()]))
            }
        case "take":
            let index = request["index"] as? Int ?? 0
            guard browser.offers.indices.contains(index) else { answer(state(["error": "no row \(index)"])); return }
            browser.take(browser.offers[index])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { answer(state()) }
        case "walk":
            browser.walk(request["step"] as? Int ?? 1)
            answer(state(["picked": browser.picked ?? -1, "completed": browser.completed]))
        case "go":
            browser.submit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { answer(state()) }
        case "esc": browser.dismiss(); answer(state())
        case "sendable":
            answer(["sendable": EngineSuggest.sendable(request["text"] as? String ?? "")])
        default: answer(state())
        }
    }

    func siteSearch(in browser: Browser) {
        let answer = channel.send
        // Search a site from the address field (SiteSearch.swift): what
        // it offers and holds, Tab, ⌫ in an empty field, Esc, Return,
        // and the sites it has learned. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "sitesearch only works on a --test run"]); return }
        func state(_ extra: [String: Any] = [:]) -> [String: Any] {
            var out: [String: Any] = [
                "offer": browser.siteOffer?.name ?? "", "chip": browser.siteChip?.name ?? "",
                "typed": browser.typed, "offers": browser.offers.map { [$0.key, $0.url.absoluteString] },
                "editing": browser.editing, "learned": browser.pageServices.learnedSites.learned.map { [$0.name, $0.host, $0.template] },
                "address": browser.active?.address?.absoluteString ?? "",
            ]
            out.merge(extra) { _, new in new }
            return out
        }
        switch request["action"] as? String ?? "state" {
        case "tab": answer(state(["took": browser.lockSiteOffer()]))
        case "delete":
            guard let field = Bench.addressField(in: (browser.window ?? browser.windows.frontWindow)?.contentView),
                  let editor = field.currentEditor() as? NSTextView else { answer(["error": "no field editor"]); return }
            editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            answer(state())
        case "esc": browser.dismiss(); answer(state())
        case "go":
            browser.submit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { answer(state(["pending": browser.active?.pending?.absoluteString ?? ""])) }
        case "learn":
            guard let page = (request["page"] as? String).flatMap(URL.init(string:)),
                  let description = (request["description"] as? String).flatMap(URL.init(string:)) else {
                answer(["error": "sitesearch learn needs page and description"]); return
            }
            let sites = browser.pageServices.learnedSites
            let visit = sites.generation
            Task { @MainActor in
                await sites.learn(from: page, description: description, since: visit)
                answer(state())
            }
        case "adopt":
            // A learned site kept as learn keeps one, past the fetch: the
            // name a description gives itself is never read.
            browser.pageServices.learnedSites.adopt(host: request["host"] as? String ?? "", template: request["template"] as? String ?? "")
            answer(state())
        case "forget": browser.pageServices.learnedSites.forget(); answer(state())
        default: answer(state())
        }
    }

    func bookmark(in browser: Browser) {
        let answer = channel.send
        // A bookmark picked from the button's list, through the same
        // call the list makes: how long until WebKit is loading it, and
        // until the run loop rests. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "bookmark only works on a --test run — it would load a page in your tab"]); return }
        guard let url = (request["url"] as? String).flatMap(Address.url(from:)) else { answer(["error": "bookmark needs a url"]); return }
        // "new": into a new tab, whose page has yet to be built.
        if request["new"] as? Bool == true { browser.newTab() }
        guard let tab = browser.active else { answer(["error": "no tab to open it in"]); return }
        browser.bookmarksOpen = true
        let built = tab.built != nil
        var loading: Double?
        let start = CACurrentMediaTime()
        let watch = tab.nav.$loading.first(where: { $0 }).sink { _ in loading = (CACurrentMediaTime() - start) * 1000 }
        browser.pickBookmark(url)
        let returned = (CACurrentMediaTime() - start) * 1000
        channel.keep(Bench.whenResting(since: start).sink { rested in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                watch.cancel()
                answer(["returned": returned, "loading": loading ?? -1, "rested": rested,
                        "viewWasBuilt": built, "listStillOpen": browser.bookmarksOpen, "sameTab": browser.active?.id == tab.id])
            }
        })
    }

    func addressBar(in browser: Browser) {
        let answer = channel.send
        // The bookmarks bar as laid out in this window, off every screen:
        // its top level, which of them its » holds, and that menu, every
        // folder in it opened. "width": the window that wide first (a
        // hidden probe's, on no screen). "pick": the »'s item of that
        // title chosen, as a click on it would. "iconsOnly": Settings'
        // Show icons only switched first; the answer has each one's
        // tooltip ("tips"). "path": a PNG of the bar as drawn there.
        guard Store.testing else { answer(["error": "bar only works on a --test run — it would size your window"]); return }
        guard let window = browser.window else { answer(["error": "no window"]); return }
        if let on = request["iconsOnly"] as? Bool { browser.prefs.bookmarksIconsOnly = on }
        if let on = request["newTabOnly"] as? Bool { browser.prefs.bookmarksNewTabOnly = on }
        if let width = request["width"] as? Double {
            var frame = window.frame
            frame.size.width = width
            window.setFrame(frame, display: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            window.contentView?.layoutSubtreeIfNeeded()
            let hiddenIDs = browser.barProbe?.hidden ?? []
            let roots = browser.bookmarks.roots
            let hidden = roots.filter { hiddenIDs.contains($0.id) }
            let menu = browser.windows.bookmarkMenu.overflow(hidden, title: "More Bookmarks")
            @MainActor func lines(_ items: [NSMenuItem], _ depth: Int) -> [[String: Any]] {
                items.flatMap { item -> [[String: Any]] in
                    var out: [[String: Any]] = [["depth": depth, "title": item.title, "folder": item.submenu != nil]]
                    if let sub = item.submenu {
                        browser.windows.bookmarkMenu.menuNeedsUpdate(sub)
                        // A folder's Open All at its foot left out, as `marks` does.
                        out += lines(sub.items.filter { !$0.isSeparatorItem && $0.tag != 0x5EAD }, depth + 1)
                    }
                    return out
                }
            }
            let before = browser.tabs.count
            if let pick = request["pick"] as? String, let index = menu.items.firstIndex(where: { $0.title == pick }) {
                menu.performActionForItem(at: index)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let frames = roots.map { node -> [Double] in
                    let f = browser.barProbe?.frames[node.id] ?? .zero
                    return [Double(f.minX), Double(f.minY), Double(f.width), Double(f.height)]
                }
                let iconsOnly = browser.prefs.bookmarksIconsOnly
                var saved = ""
                if let path = request["path"] as? String, let view = window.contentView {
                    let laid = roots.compactMap { browser.barProbe?.frames[$0.id] }.filter { $0.height > 0 }
                    let top = (laid.map(\.minY).min() ?? 0) - 4
                    let strip = NSRect(x: 0, y: view.isFlipped ? top : view.bounds.height - top - BookmarksBar.height,
                                       width: view.bounds.width, height: BookmarksBar.height)
                    if let picture = view.bitmapImageRepForCachingDisplay(in: strip) {
                        view.cacheDisplay(in: strip, to: picture)
                        if (try? picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil { saved = path }
                    }
                }
                answer(["width": Double(window.frame.width), "roots": roots.map(\.label), "frames": frames,
                        "iconsOnly": iconsOnly, "saved": saved,
                        "tips": roots.map { BookmarksBar.Item.tip($0, iconsOnly: iconsOnly) },
                        "bare": roots.map { BookmarksBar.Item.bare($0, iconsOnly: iconsOnly) },
                        "hidden": hidden.map(\.label), "menu": lines(menu.items, 0),
                        "tabsBefore": before, "tabsAfter": browser.tabs.count,
                        "active": browser.active?.address?.absoluteString ?? "",
                        // How far down the window the page on screen starts:
                        // the bar's height more while the bar is up.
                        "pageTop": browser.active?.built.flatMap { web -> Double? in
                            guard web.window === window, let content = window.contentView else { return nil }
                            let r = web.convert(web.bounds, to: nil)
                            return Double(content.bounds.height - r.maxY)
                        } ?? -1,
                        "barForTab": browser.bookmarksBarForTab])
            }
        }
    }

    func marks(in browser: Browser) {
        let answer = channel.send
        // Each bookmark wherever it is shown, nothing drawn on a screen:
        // the bar's buttons laid out off every screen, with their size;
        // each of the bar's folders as the menu it opens, and the menu
        // bar's Bookmarks menu, every folder in them opened; and the
        // button's list, row by row — each with what it reads and
        // whether it wears the site's icon or a letter in its place.
        guard Store.testing else { answer(["error": "marks only works on a --test run"]); return }
        // Exercise the row's Rename… sheet. A hidden sheet doesn't get
        // the keyboard, so fill its name field and return its answer.
        if let id = (request["askRename"] as? String).flatMap(UUID.init), let name = request["name"] as? String {
            guard let node = browser.bookmarks.bookmark(id), let window = browser.window, browser.windows.frontWindow === window
            else { answer(["error": "no bookmark or window for Rename"]); return }
            browser.bookmarkCommands(for: browser.bookmarks).rename(node)
            guard let sheet = window.attachedSheet, let field = sheet.initialFirstResponder as? NSTextField
            else { answer(["error": "no Rename field"]); return }
            let initial = field.stringValue
            field.stringValue = name
            window.endSheet(sheet, returnCode: request["cancel"] as? Bool == true ? .alertSecondButtonReturn : .alertFirstButtonReturn)
            answer(["initial": initial])
            return
        }
        // "rename": [url, name] — typed into the ⇧⌘B card's Name field.
        if let pair = request["rename"] as? [String], pair.count == 2,
           let url = URL(string: pair[0]), let kept = browser.bookmarks.bookmark(for: url) {
            BookmarkCard.rename(kept.id, pair[1], in: browser.bookmarks)
        }
        func line(_ depth: Int, _ item: NSMenuItem) -> [String: Any] {
            ["depth": depth, "title": item.title, "folder": item.submenu != nil, "image": item.drawsImage]
        }
        let bar = browser.bookmarks.roots.map { node -> [String: Any] in
            let size = NSHostingView(rootView: BookmarksBar.Item(icons: browser.pageServices.display.icons, node: node, act: {})).fittingSize
            return ["label": node.label, "title": node.title, "unnamed": node.unnamed,
                    "width": Double(size.width), "height": Double(size.height)]
        }
        let folders = browser.bookmarks.roots.filter(\.isFolder).map { folder -> [String: Any] in
            ["folder": folder.title, "items": browser.windows.bookmarkMenu.walk(folder).map { line($0.depth, $0.item) }]
        }
        var menu: [[String: Any]] = []
        if let bar = NSApp.mainMenu, let main = bar.items.first(where: { $0.title == "Bookmarks" })?.submenu {
            // The bookmarks go in only while the menu bar is in use
            // (#1137): told it is, as a click on it would, and let go
            // of after.
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: bar)
            defer { NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: bar) }
            main.delegate?.menuNeedsUpdate?(main)
            func down(_ items: [NSMenuItem], _ depth: Int) {
                for item in items where item.tag == 0x5EAC && !item.isSeparatorItem {
                    menu.append(line(depth, item))
                    if let sub = item.submenu {
                        sub.delegate?.menuNeedsUpdate?(sub)
                        down(sub.items, depth + 1)
                    }
                }
            }
            down(main.items, 0)
        }
        func rows(_ nodes: [Bookmark], _ depth: Int) -> [[String: Any]] {
            nodes.flatMap { node -> [[String: Any]] in
                [["depth": depth, "label": node.label, "folder": node.isFolder,
                  "icon": !node.isFolder && browser.pageServices.display.icons.cached(for: node.address) != nil]] + rows(node.children ?? [], depth + 1)
            }
        }
        // "path": the button's list drawn there, every folder open, in
        // the light, off every screen.
        if let path = request["path"] as? String {
            let all = Set(Bookmarks.folders(browser.bookmarks.roots).map(\.node.id))
            let host = NSHostingView(rootView: BookmarkOutline(bookmarks: browser.bookmarks, expanded: .constant(all), open: { _ in }, openInNewTab: { _ in })
                .padding(6)
                .frame(width: 280)
                .background(Palette.ground))
            host.appearance = NSAppearance(named: .aqua)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            if let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: picture)
                try? picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
        answer(["bar": bar, "folders": folders, "menu": menu, "list": rows(browser.bookmarks.roots, 0)])
    }

    func caret(in browser: Browser) {
        let answer = channel.send
        // The field being typed in (the window's first responder): where
        // the caret and the last character are, in window points, against
        // what of the field is in sight — the field's own visible part,
        // within the clip its editor scrolls in (idea 736). Reads only.
        guard Store.testing else { answer(["error": "caret only works on a --test run"]); return }
        guard let window = browser.window ?? browser.windows.frontWindow, let editor = window.firstResponder as? NSTextView,
              let field = editor.delegate as? NSTextField
        else { answer(["error": "no field is being typed in"]); return }
        answer(Bench.caret(editor, in: field))
    }

    func fieldScroll(in browser: Browser) {
        let answer = channel.send
        // Two fingers over the middle of the field being typed in: DX
        // sideways, DY up or down, in STEPS moves, each sent to the view
        // under them there as AppKit sends a scroll. Back: the field's
        // geometry after, as "caret" tells it, and the view that was
        // under them. Test runs only.
        guard Store.testing else { answer(["error": "fieldscroll only works on a --test run"]); return }
        guard let window = browser.window ?? browser.windows.frontWindow, let editor = window.firstResponder as? NSTextView,
              let field = editor.delegate as? NSTextField, let frame = window.contentView?.superview
        else { answer(["error": "no field is being typed in"]); return }
        let dx = request["dx"] as? Double ?? 0, dy = request["dy"] as? Double ?? 0
        let steps = max(1, request["steps"] as? Int ?? 5)
        let box = field.convert(field.bounds, to: nil)
        let under = frame.hitTest(frame.convert(NSPoint(x: box.midX, y: box.midY), from: nil))
        // Began, changed for each move after, and ended with no move.
        for n in 0...steps {
            let x = n < steps ? dx / Double(steps) : 0, y = n < steps ? dy / Double(steps) : 0
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0)
            else { continue }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: n == 0 ? 1 : n < steps ? 2 : 4)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: x)
            if let event = NSEvent(cgEvent: cg) { under?.scrollWheel(with: event) }
        }
        var out = Bench.caret(editor, in: field)
        out["under"] = under.map { String(describing: type(of: $0)) } ?? ""
        answer(out)
    }

    func typeInTab(in browser: Browser) {
        let answer = channel.send
        // The field in the tab, on the tab in front: the edit begun as a
        // click on it does, what is given typed into it key by key as the
        // keyboard would, then "keys" (down, up, return, delete) pressed.
        // What the field and its list are left showing. Test runs only.
        guard Store.testing else { answer(["error": "tab-type only works on a --test run"]); return }
        guard let tab = browser.active else { answer(["error": "no tab"]); return }
        if browser.editingTab != tab.id { browser.beginTabEdit(tab) }
        let text = request["text"] as? String ?? ""
        let keys = request["keys"] as? [String] ?? []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let editor = browser.window?.firstResponder as? NSTextView,
                  let field = editor.delegate as? NSTextField else { answer(["error": "the field isn't focused"]); return }
            if request["clear"] as? Bool == true { editor.selectAll(nil); editor.deleteBackward(nil) }
            for ch in text { editor.insertText(String(ch), replacementRange: editor.selectedRange()) }
            for key in keys {
                switch key {
                case "down": editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
                case "up": editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
                case "return": editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                case "delete": editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
                default: break
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let selected = editor.selectedRange()
                var shot = ""
                if let path = request["picture"] as? String, browser.popovers.tabOffers.picture(to: path, in: browser) { shot = path }
                answer(["field": field.stringValue, "selected": [selected.location, selected.length],
                        "offers": browser.tabOffers.map { "\($0.key) | \($0.url.absoluteString)" },
                        "picked": browser.tabPicked ?? -1, "listShown": browser.popovers.tabOffers.isShown(in: browser),
                        "editing": browser.editingTab != nil, "draft": browser.tabDraft,
                        "active": browser.active?.address?.absoluteString ?? "", "picture": shot])
            }
        }
    }

    func findText(in browser: Browser) {
        let answer = channel.send
        // Find on Page as typed into its bar, then Next or Previous
        // pressed, and what the bar says once the page has answered.
        guard Store.testing else { answer(["error": "find only works on a --test run"]); return }
        let start = Date()
        browser.finding = true
        browser.matchCase = request["case"] as? Bool ?? false
        browser.wholeWords = request["words"] as? Bool ?? false
        // The same words again would count as Next, as they do in the bar.
        let text = request["text"] as? String ?? ""
        if browser.needle != text { browser.needle = text }
        for _ in 0..<(request["next"] as? Int ?? 0) { browser.look(forward: true) }
        for _ in 0..<(request["back"] as? Int ?? 0) { browser.look(forward: false) }
        func settled(_ tries: Int) {
            let status = browser.findStatus
            if (status != nil && !browser.findBusy) || tries > 200 {
                answer(["status": status ?? "", "ms": Int(Date().timeIntervalSince(start) * 1000)])
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { settled(tries + 1) }
        }
        settled(0)
    }

    func translate(in browser: Browser) {
        let answer = channel.send
        // Translate Page on a tab, as its menu does, answered once the
        // first pass is in (what it measured); original puts it back;
        // state is the tab's sign, its frames, the last page menu and
        // the languages always translated; always/never LANG are the
        // sign's Always Translate. Changing anything: test runs only.
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        let action = request["action"] as? String ?? "start"
        guard Store.testing || ["state", "start", "original"].contains(action) else {
            answer(["error": "translate \(action) only works on a --test run"]); return
        }
        let state: () -> [String: Any] = {
            var mark: [String: Any] = [:]
            if let m = tab.translation {
                mark = ["from": m.from ?? "", "to": m.to]
                switch m.phase {
                case .working: mark["phase"] = "working"
                case .done: mark["phase"] = "done"
                case .failed(let message): mark["phase"] = "failed"; mark["message"] = message
                }
            }
            return [
                "enabled": PageTranslator.enabled, "available": PageTranslator.available,
                "mark": mark, "running": tab.translator != nil, "frames": tab.translateFrames.count,
                "report": tab.translator?.report ?? [:], "menu": tab.built?.translateItem()?.title ?? "",
                "always": browser.prefs.translateAlways.sorted(), "tabAlways": tab.translateLanguages.sorted(),
                "wake": tab.translateOnWake?.to ?? "", "shy": tab.shy,
            ]
        }
        switch action {
        case "original":
            tab.translator?.end(restore: true)
            answer(state())
        case "state":
            answer(state())
        case "toggle":
            // What choosing the page menu's item does.
            guard let item = tab.built?.translateItem() else { answer(["error": "no Translate Page item"]); return }
            tab.built?.perform(item.action, with: item)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { answer(state()) }
        case "always", "never":
            guard let code = request["lang"] as? String else { answer(["error": "translate always|never LANG"]); return }
            tab.setAlwaysTranslates(code, action == "always")
            answer(state())
        default:
            let target = (request["lang"] as? String).map(Locale.Language.init(identifier:))
            let reply = PageReply<[String: Any]>(dismissed: ["error": "page closed"]) { reports in
                reports.sink { report in
                    var result = state()
                    result["report"] = report
                    answer(result)
                }
            }
            PageTranslator.start(tab, to: target, reply: reply)
        }
    }

    func visible(_ verb: String) {
        let answer = channel.send
        // Refused: it lent the tab to a window of its own, off every
        // screen, so that WebKit would count the page as seen. No bench
        // verb makes a window for now, off screen or not, after windows
        // reached a screen during test runs; what needs a page to be
        // seen is checked on a release candidate instead.
        answer(["error": "visible is switched off: it made a window, and no bench verb makes one for now — check this on a release candidate"])
    }
}
