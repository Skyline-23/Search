import AppKit
import AuthenticationServices
import Combine
import SwiftUI
import WebKit

extension Bench.Invocation {
    func readLayouts(in browser: Browser) {
        let answer = channel.send
        // Test runs only: every frame the pages on screen take, looked at
        // every few milliseconds and after each pass of the run loop, for
        // `seconds`, each change once with when it came. With `immerse`,
        // a page's full screen is faked in or out first, as the page's own
        // word that it is going or back would (Forms.swift); nothing goes
        // full screen. How many times a change of chrome moves the page
        // (Tests/fullscreen_exit.py).
        guard Store.testing else { answer(["error": "layouts is for test runs"]); return }
        let seconds = min(10, request["seconds"] as? Double ?? 1.5)
        let record = LayoutRecord(browser: browser)
        record.look()
        if let on = request["immerse"] as? Bool {
            guard let tab = request["id"] == nil ? browser.active : Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
            tab.immersed = on
        }
        record.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            record.stop()
            answer(["layouts": record.seen])
        }
    }

    func columnMenu(in browser: Browser) {
        let answer = channel.send
        // A right-click at X Y of the window (from its top left) as the
        // column takes it: what the click lands on, and the menu that
        // comes up there — the column's own (ColumnMenu), a row's, or
        // none. "paste": text offered for this menu alone,
        // which Paste and Go reads instead of the Mac's clipboard.
        // "pick": that item chosen. Only on a SEARCH_PROBE run; nothing
        // is drawn and no menu is shown.
        guard Store.testing else { answer(["error": "columnmenu only works on a --test run"]); return }
        guard let window = browser.window, let frame = window.contentView?.superview,
              let x = request["x"] as? Double, let y = request["y"] as? Double
        else { answer(["error": "columnmenu needs an x and a y"]); return }
        guard let probe = browser.menuProbe else { answer(["error": "no menu probe"]); return }
        let (hit, menu) = probe.inspect(browser, pasting: request["paste"] as? String ?? "") {
            let point = NSPoint(x: x, y: Double(window.frame.height) - y)
            let hit = frame.hitTest(frame.convert(point, from: nil))
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            var menu = event.flatMap { hit?.menu(for: $0) }
            // "climb": up the views until one has a menu, as a right-click
            // no view under it answers is passed up to the next (a panel of
            // the Spaces overview lands on a container of SwiftUI's own).
            if request["climb"] as? Bool == true, let event {
                var view = hit?.superview
                while menu == nil, let at = view { menu = at.menu(for: event); view = at.superview }
            }
            return (hit, menu)
        }
        let titles = menu?.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title) ?? []
        let before = browser.tabs.count
        // A submenu's items by its title, for "Move to Group › New Group".
        var submenus: [String: [String]] = [:]
        for item in menu?.items ?? [] {
            if let sub = item.submenu {
                submenus[item.title] = sub.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)
            }
        }
        // "name": what a Rename… sheet the pick asks for is answered with.
        browser.windows.questions.testingName = request["name"] as? String
        defer { browser.windows.questions.testingName = nil }
        // "pick": an item, or one in a submenu as "Parent › Item".
        if let pick = request["pick"] as? String, var at = menu {
            let path = pick.components(separatedBy: " › ")
            for (n, title) in path.enumerated() {
                guard let index = at.items.firstIndex(where: { $0.title == title }) else { break }
                if n == path.count - 1 { at.performActionForItem(at: index) }
                else if let sub = at.items[index].submenu { at = sub } else { break }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (request["pick"] == nil ? 0 : 0.6)) {
            // Every space's panel as the Spaces overview draws it.
            let spread: [[String: Any]] = browser.spaces.map { space in
                ["name": space.name, "here": space.id == browser.spaceID,
                 "groups": browser.spreadGroups(space.id).map { ["id": $0.id.uuidString, "name": $0.name] },
                 "tabs": browser.spreadRow(space.id).tabs.filter { !$0.isBlank }.map { tab in
                    ["url": tab.address?.absoluteString ?? "", "name": tab.name ?? "", "pinned": tab.pin != nil,
                     "group": tab.groupID?.uuidString ?? "", "muted": tab.muted] as [String: Any]
                 }] as [String: Any]
            }
            answer(["hit": hit.map { String(describing: type(of: $0)) } ?? "", "items": titles,
                    "submenus": submenus, "spread": spread, "spreadOut": browser.spacesSpread,
                    "spaceName": browser.space.name,
                    "tabsBefore": before, "tabsAfter": browser.tabs.count,
                    "urls": browser.tabs.map { $0.address?.absoluteString ?? "" },
                    "tuning": browser.tuning, "settingsPage": browser.settingsPage.rawValue,
                    "folders": browser.pinFolders.map(\.name), "launching": browser.launching,
                    "activeBlank": browser.active?.isBlank ?? false])
        }
    }

    func probe(in browser: Browser) {
        let answer = channel.send
        // The state of the window itself, for the bug that is not in a
        // page: which panels are up, whether something modal has the
        // app, and every window the app owns.
        var out: [String: Any] = [
            "settings": browser.tuning,
            "welcome": browser.welcoming,
            "passwords": browser.managing,
            // A question hanging from the window (Ask), still unanswered.
            "sheet": browser.window?.attachedSheet != nil,
            // The button of that question that Return presses.
            "sheetReturn": browser.window?.attachedSheet?.defaultButtonCell?.title ?? "",
            "history": browser.recalling,
            "downloads": browser.hoarding,
            // History › Archived Tabs…: up or not, and what it holds
            // for this window's profile, newest first.
            "archive": browser.archiving,
            "archived": browser.archive.tabs.map { ["url": $0.url.absoluteString, "title": $0.title] },
            "bookmarks": browser.bookmarking,
            // The dropdown off the button, the ⇧⌘B card in it, and how
            // many are kept, for every window alike.
            "bookmarksOpen": browser.bookmarksOpen,
            "bookmarkCard": browser.bookmarkCard != nil,
            "bookmarkCount": browser.bookmarks.count,
            "import": browser.bringingIn != nil,
            "field": browser.editing,
            "suggesting": browser.suggesting != nil,
            "offering": browser.offering != nil,
            "modal": NSApp.modalWindow.map { "\(type(of: $0)) “\($0.title)”" } ?? "",
            "look": browser.prefs.look.rawValue,
            "sidebar": browser.prefs.sidebar,
            "sidePosition": browser.prefs.sidePosition.rawValue,
            "sideWidth": Double(browser.prefs.sideWidth),
            // The column as drawn, and whether it is icons only.
            "columnWidth": Double(browser.prefs.columnWidth),
            "sideIcons": browser.prefs.sideIcons,
            "appearance": NSApp.appearance?.name.rawValue ?? "system",
            "key": NSApp.keyWindow.map { "\(type(of: $0)) “\($0.title)”" } ?? "",
            // What the keyboard goes to in the key window, or the browser's: a find field,
            // a page, or a button it shouldn't be.
            "responder": (NSApp.keyWindow ?? browser.windows.frontWindow)?.firstResponder.map { "\(type(of: $0))" } ?? "",
        ]
        // What decides whether the page in front counts as seen and as
        // focused (idea 949): its window, whether that window is visible,
        // key and uncovered, whether the page or a view around it is
        // hidden, whether it has the keys, and every other web view
        // the app holds showing the same address, in which window.
        if let tab = browser.active, let web = tab.built {
            func pages(_ view: NSView) -> [WKWebView] { ((view as? WKWebView).map { [$0] } ?? []) + view.subviews.flatMap(pages) }
            let address = web.url?.absoluteString
            let copies = NSApp.windows.flatMap { window in
                (window.contentView.map(pages) ?? []).filter { $0 !== web && address != nil && $0.url?.absoluteString == address }
                    .map { ["window": "\(type(of: window))", "hidden": $0.isHiddenOrHasHiddenAncestor, "sameWindow": window === web.window] }
            }
            out["pageActivity"] = [
                "inBrowserWindow": web.window != nil && web.window === browser.window,
                "window": web.window.map { "\(type(of: $0))" } ?? "",
                "windowVisible": web.window?.isVisible ?? false,
                "windowKey": web.window?.isKeyWindow ?? false,
                "windowUncovered": web.window?.occlusionState.contains(.visible) ?? false,
                "appActive": NSApp.isActive,
                "appHidden": NSApp.isHidden,
                "pageHidden": web.isHiddenOrHasHiddenAncestor,
                "alpha": Double(web.alphaValue),
                "hasKeys": (web.window?.firstResponder as? NSView).map { $0 === web || $0.isDescendant(of: web) } ?? false,
                "windowResponder": web.window?.firstResponder.map { "\(type(of: $0))" } ?? "",
                "copies": copies,
            ] as [String: Any]
        }
        // Whether that is the address field's own editor: a find field or
        // a tab's title being renamed is an NSTextView too.
        if let window = browser.window ?? browser.windows.frontWindow, let editor = window.firstResponder as? NSTextView {
            out["responderIsAddress"] = Bench.addressField(in: window.contentView)?.currentEditor() === editor
        } else {
            out["responderIsAddress"] = false
        }
        // What the address field shows, typed and offered ending alike;
        // over a private tab, only in a test run, as in `tabs`.
        let hidden = { (tab: Tab?) in !Store.testing && tab?.shy == true }
        out["fieldText"] = hidden(browser.active) ? ""
            : Bench.addressField(in: (browser.window ?? browser.windows.frontWindow)?.contentView)?.stringValue ?? ""
        // What the empty field asks for, and its name for VoiceOver.
        let shown = Bench.addressField(in: (browser.window ?? browser.windows.frontWindow)?.contentView)
        out["placeholder"] = shown?.placeholderAttributedString?.string ?? shown?.placeholderString ?? ""
        out["fieldName"] = shown?.accessibilityLabel() ?? ""
        // Where the field sits in the window, from its top-left, in
        // points, for what is over what (see `hit`).
        if let shown, let window = browser.window ?? browser.windows.frontWindow {
            let r = shown.convert(shown.bounds, to: nil)
            out["fieldFrame"] = [Int(r.minX), Int(window.frame.height - r.maxY), Int(r.width), Int(r.height)]
        }
        out["windows"] = NSApp.windows.map { window -> [String: Any] in
            [
                "kind": "\(type(of: window))",
                "title": window.title,
                "visible": window.isVisible,
                "level": window.level.rawValue,
                "frame": [Int(window.frame.minX), Int(window.frame.minY), Int(window.frame.width), Int(window.frame.height)],
                "number": window.windowNumber,
            ]
        }
        if let window = browser.window ?? browser.windows.frontWindow {
            out["lights"] = Bench.lights(of: window)
            out["ownLights"] = Bench.ownLights(of: window)
        }
        if let tab = browser.active, let web = tab.built, let window = browser.window ?? browser.windows.frontWindow, web.window === window {
            let frame = web.convert(web.bounds, to: nil)
            out["activePageFrame"] = [
                Int(frame.minX), Int(window.frame.height - frame.maxY),
                Int(frame.width), Int(frame.height),
            ]
        }
        out["keysQuieted"] = browser.pageServices.input.quieted
        // Settings › General › Web Inspector, as each page's WebKit has it.
        let asked = NSSelectorFromString("_developerExtrasEnabled")
        out["inspector"] = browser.tabs.compactMap { tab -> Bool? in
            guard let preferences = tab.built?.configuration.preferences, preferences.responds(to: asked) else { return nil }
            return preferences.value(forKey: "developerExtrasEnabled") as? Bool
        }
        // Settings › General › Pages at 120 Hz, as each page's WebKit has
        // it: true is held near 60, WebKit's own default.
        out["prefersNear60FPS"] = browser.tabs.compactMap { tab -> Bool? in
            guard let preferences = tab.built?.configuration.preferences else { return nil }
            return FrameRate.prefersNear60(preferences)
        }
        // The column folded away, out for a look, and the lights with it (see Fold.swift).
        out["peek"] = hidden(browser.peekTab) ? "" : browser.peekTab?.address?.absoluteString ?? ""
        out["peekFrom"] = browser.peekFrom?.uuidString ?? ""
        // The peeks waiting on tabs that aren't in front, by the tab
        // each belongs to (see Peek.swift).
        out["parkedPeeks"] = browser.parkedPeeks.map { from, pages in
            ["from": from.uuidString,
             "url": pages.last?.address?.absoluteString ?? "",
             "urls": pages.map { $0.address?.absoluteString ?? "" }]
        }
        // The whole front stack, bottom first, and the tabs of the pages
        // showing with it (see Peek.swift).
        out["peeks"] = browser.allPeekPages.map { $0.address?.absoluteString ?? "" }
        out["peekMission"] = browser.peekMission
        out["peeksShown"] = browser.peekInFront
            ? (browser.peekBelow + [browser.peekTab].compactMap { $0 }).map { Bench.short($0) }
            : []
        // Over the page now, or hidden while its tab is not (see peekInFront).
        out["peekShown"] = browser.peekInFront
        // The size the peek's page is drawn at (see Tab.applyRememberedZoom).
        out["peekZoom"] = Double(browser.peekTab?.built?.pageZoom ?? 0)
        out["fetching"] = ["showing": browser.gauge.showing, "fraction": browser.gauge.fraction ?? -1, "done": browser.gauge.done]
        // Where the peek's page sits in the window, from its top-left corner, in points.
        if let web = browser.peekTab?.built, let window = web.window {
            let r = web.convert(web.bounds, to: nil)
            out["peekFrame"] = [Int(r.minX), Int(window.frame.height - r.maxY), Int(r.width), Int(r.height)]
        }
        // How far WebKit's drawing in the peek's page, and in the page in
        // front, is from the screen's pixels at its worst corner, in pixels
        // (see PageView.setFrameSize); the view's own layer draws none of it.
        func offGrid(_ web: WKWebView?) -> Double? {
            guard let top = web?.layer, let window = web?.window,
                  let root = window.contentView?.superview?.layer else { return nil }
            let scale = window.backingScaleFactor
            var most: CGFloat = 0
            func walk(_ layer: CALayer, depth: Int) {
                let r = layer.convert(layer.bounds, to: root)
                for v in [r.minX, r.minY, r.maxX, r.maxY] { most = max(most, abs(v * scale - (v * scale).rounded())) }
                if depth < 9 { layer.sublayers?.forEach { walk($0, depth: depth + 1) } }
            }
            top.sublayers?.forEach { walk($0, depth: 1) }
            return Double(most)
        }
        if let off = offGrid(browser.peekTab?.built) { out["peekOffGrid"] = off }
        // And where WebKit's own drawing lies in the peek's view: its first
        // layer's edges less the view's, in points. Nothing, filling it.
        if let web = browser.peekTab?.built, let inner = web.layer?.sublayers?.first {
            let f = inner.frame, b = web.bounds
            out["peekInner"] = [f.minX - b.minX, f.minY - b.minY, f.maxX - b.maxX, f.maxY - b.maxY].map { Double($0) }
        }
        if let off = offGrid(browser.active?.built) { out["pageOffGrid"] = off }
        out["folded"] = browser.folded
        out["peeking"] = browser.peeking
        out["sideHides"] = browser.prefs.sideHides
        // The page as a card (see Browser.asCards), and what it is made of.
        out["cards"] = ["switch": browser.prefs.cards, "fullScreen": browser.fullScreen, "on": browser.asCards,
                        "windowFullScreen": (browser.window ?? browser.windows.frontWindow)?.styleMask.contains(.fullScreen) ?? false]
        out["lightsHidden"] = Fold.titlebar(in: browser.windows.frontWindow)?.isHidden ?? false
        out["siteCard"] = browser.popovers.siteCard.shownTab(in: browser) != nil
        out["siteCardTab"] = browser.popovers.siteCard.shownTab(in: browser).map { String($0.id.uuidString.prefix(8)).lowercased() } ?? ""
        out["siteCardFrames"] = browser.popovers.siteCard.geometry(browser)
        // The row across the top: its tabs as laid out, the run shown
        // (narrower only when it scrolls), and whether it scrolls.
        out["topRun"] = ["tabs": Double(browser.topRun.contentWidth), "run": Double(browser.topRun.frame.width),
                         "scrolls": browser.topRun.overflowing]
        out["tabEditing"] = browser.editingTab.map { String($0.uuidString.prefix(8)).lowercased() } ?? ""
        out["tabRenaming"] = browser.renamingTab
        // Each tab's own name, if it has been given one (Rename).
        out["tabNames"] = browser.tabs.map { $0.name ?? "" }
        // "Press Esc again to leave full screen", up over a page filling
        // the screen (Settings › General › Press Esc twice to leave full
        // screen).
        out["escapeReminder"] = browser.pageServices.input.escape.showing
        // A page asking for the pointer (PointerLock): the last answer,
        // whether a page holds it, and whether "Press Esc to show your
        // pointer" is up.
        out["pointerLock"] = ["answered": browser.pageServices.input.pointer.answered, "asked": browser.pageServices.input.pointer.asked,
                              "held": browser.pageServices.input.pointer.page != nil, "hint": browser.pageServices.input.pointer.showing]
        // Whether this Mac lets the browser use its passkeys at all — the
        // one-time permission macOS asks a browser other than Safari for.
        switch ASAuthorizationWebBrowserPublicKeyCredentialManager().authorizationStateForPlatformCredentials {
        case .authorized: out["passkeyAccess"] = "authorized"
        case .denied: out["passkeyAccess"] = "denied"
        default: out["passkeyAccess"] = "notDetermined"
        }
        out["dialogs"] = browser.pageDialogs.probe?.asked ?? []
        out["asking"] = browser.asking.map { "\($0.host) \($0.wants)" + ($0.once ? " once" : "") + ($0.keeps ? "" : " unkept") } ?? ""
        out["locationAnswered"] = browser.prompts.probeLocation
        out["passkeyAsks"] = browser.signIn.passkeys.activity.asked
        out["handedOff"] = browser.windows.linkProbe.handedOff
        // Email links: compose pages opened, links handed on (Webmail.swift).
        out["mail"] = browser.windows.linkProbe.mail
        out["passkeyLast"] = browser.signIn.passkeys.activity.last
        answer(out)
    }

    func press(in browser: Browser, windows registry: Browsers) {
        let answer = channel.send
        // A key pressed on the app as a whole, through its event queue —
        // so its own shortcuts see it first, as they do a real press;
        // `key` goes straight to a page instead. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "press only works on a --test run — it would press keys in your browser"]); return }
        guard let code = request["code"] as? Int, let chars = request["chars"] as? String
        else { answer(["error": "press needs a key code and the characters it types"]); return }
        var flags: NSEvent.ModifierFlags = []
        for name in request["mods"] as? [String] ?? [] {
            switch name {
            case "cmd": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "ctrl": flags.insert(.control)
            case "opt": flags.insert(.option)
            // An arrow key's own flags, as the keyboard sends them.
            case "arrow": flags.formUnion([.numericPad, .function])
            default: break
            }
        }
        // "repeat": the press a key held down sends again and again.
        let repeats = (request["mods"] as? [String] ?? []).contains("repeat")
        // "window": "little", in the newest small window instead.
        // "sheet": to the question hanging from the window, as a key
        // typed while it is up goes to it.
        let number = request["window"] as? String == "little" || request["little"] as? Bool == true
            ? registry.littleWindows.all.last?.windowNumber ?? 0
            : (request["sheet"] as? Bool == true ? browser.window?.attachedSheet : nil)?.windowNumber
                ?? (browser.window ?? browser.windows.frontWindow)?.windowNumber ?? 0
        // "letgo": the modifiers let go of, as a flags change with
        // none left, after the press.
        // A modifier pressed or released on its own (e.g. the numbers on
        // tabs): AppKit sends flagsChanged, not a character keyDown.
        let flagsOnly = request["flagsOnly"] as? Bool == true
        let types: [NSEvent.EventType]
        if flagsOnly { types = [.flagsChanged] }
        else if request["letgo"] as? Bool == true { types = [.keyDown, .keyUp, .flagsChanged] }
        else { types = [.keyDown, .keyUp] }
        for type in types {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: type == .flagsChanged && !flagsOnly ? [] : flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: number, context: nil,
                characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: repeats && type == .keyDown, keyCode: UInt16(code)
            ) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            answer(["active": browser.active.map { String($0.id.uuidString.prefix(8)).lowercased() } ?? ""])
        }
    }

    func resize(in browser: Browser) {
        let answer = channel.send
        // The window taken to another size in steps, a frame apart, the
        // way a hand drags its corner — for what that does to the title
        // bar. It moves the window, so only on a SEARCH_PROBE run.
        guard Store.testing else {
            answer(["error": "resize only works on a --test run — it would move your window"])
            return
        }
        guard let window = browser.window ?? browser.windows.frontWindow,
              let width = request["width"] as? Double, let height = request["height"] as? Double
        else { answer(["error": "resize needs a width and a height"]); return }
        let steps = max(1, request["steps"] as? Int ?? 12)
        let from = window.frame
        func step(_ n: Int) {
            let t = CGFloat(n) / CGFloat(steps)
            var frame = from
            frame.size.width = from.width + (CGFloat(width) - from.width) * t
            frame.size.height = from.height + (CGFloat(height) - from.height) * t
            frame.origin.y = from.maxY - frame.height
            window.setFrame(frame, display: true)
            if n < steps {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { step(n + 1) }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    answer(["size": [Int(window.frame.width), Int(window.frame.height)], "lights": Bench.lights(of: window)])
                }
            }
        }
        step(1)
    }

    func pointer(in browser: Browser) {
        let answer = channel.send
        // What a page's own tracking areas hand their owners as the
        // pointer goes over it — a move, or the pointer coming in — and a
        // press, at a point of the window from its top-left, straight to
        // the page's view whatever lies over it there (see PageView's
        // covered). The window never sees them, the probe being hidden.
        // Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "pointer only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser), let web = tab.built, let window = web.window,
              let x = request["x"] as? Double, let y = request["y"] as? Double
        else { answer(["error": "pointer needs a tab's id, an x and a y"]); return }
        let point = NSPoint(x: x, y: Double(window.frame.height) - y)
        let stamp = ProcessInfo.processInfo.systemUptime
        func mouse(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: stamp,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                               clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        // A move or an entry goes where AppKit sends it: to the owner of
        // each of the page's tracking areas that asked for it, which for
        // WebKit's own is not the view (see PointerGate).
        func track(_ option: NSTrackingArea.Options, _ selector: Selector, _ event: NSEvent) {
            for area in web.trackingAreas where area.options.contains(option) {
                if let owner = area.owner as? NSObject, owner.responds(to: selector) { _ = owner.perform(selector, with: event) }
            }
        }
        switch request["what"] as? String ?? "move" {
        case "press":
            if let down = mouse(.leftMouseDown) { web.mouseDown(with: down) }
            if let up = mouse(.leftMouseUp) { web.mouseUp(with: up) }
        case "enter":
            if let entered = NSEvent.enterExitEvent(with: .mouseEntered, location: point, modifierFlags: [], timestamp: stamp,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                    trackingNumber: 0, userData: nil) {
                track(.mouseEnteredAndExited, #selector(NSResponder.mouseEntered(with:)), entered)
            }
        default:
            if let moved = mouse(.mouseMoved) { track(.mouseMoved, #selector(NSResponder.mouseMoved(with:)), moved) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            // "covered": the page took it as under cover, and heard nothing.
            answer(["peek": browser.peekTab?.address?.absoluteString ?? "", "peeking": browser.peeking,
                    "covered": web.covered,
                    "ungated": web.trackingAreas.filter { $0.owner !== web && !($0.owner is PointerGate) }.count])
        }
    }

    func edgeRequest(in browser: Browser) {
        let answer = channel.send
        // What the hidden column's edge asks the page under a point of
        // the window (from its top-left) before it comes (EdgeAsk, idea
        // 1308): true, the page has something to press there.
        guard Store.testing else { answer(["error": "edgeask only works on a --test run"]); return }
        guard let window = browser.window, let x = request["x"] as? Double, let y = request["y"] as? Double
        else { answer(["error": "edgeask needs an x and a y"]); return }
        let point = NSPoint(x: x, y: Double(window.frame.height) - y)
        browser.columnMotion.edge.ask(window, at: point)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            answer(["pages": browser.columnMotion.edge.pageHas(window, at: point).map { $0 as Any } ?? NSNull()])
        }
    }

    func loadingLine(in browser: Browser) {
        let answer = channel.send
        // The line along the page's top while it loads (idea 269, #1650):
        // each one in the window, whether it shows, how far along, and
        // where, in the window's points from its top left.
        guard let window = browser.window, let root = window.contentView else { answer(["error": "no window"]); return }
        var lines: [[String: Any]] = []
        func walk(_ view: NSView) {
            if let line = view as? LoadingLine.LineView {
                let f = line.convert(line.bounds, to: nil)
                lines.append(["shown": line.shown, "fraction": line.fraction,
                              "frame": [f.minX, window.frame.height - f.maxY, f.width, f.height]])
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        answer(["lines": lines, "folded": browser.folded, "sidebar": browser.prefs.sidebar])
    }

    func hitTest(in browser: Browser) {
        let answer = channel.send
        // What a press at a point of the window lands on, and whether
        // AppKit would carry the window off on a drag from there — the
        // question behind a tab that moved the window instead of itself.
        // Only looked at, unless asked for a double-click.
        guard let window = browser.window ?? browser.windows.frontWindow, let x = request["x"] as? Double, let y = request["y"] as? Double,
              let frame = window.contentView?.superview
        else { answer(["error": "hit needs an x and a y"]); return }
        let point = NSPoint(x: x, y: Double(window.frame.height) - y)
        let hit = frame.hitTest(frame.convert(point, from: nil))
        let left = request["click"] as? Bool == true
        if request["middle"] as? Bool == true || left {
            // The middle button pressed and let go there — or, "click",
            // the left one, "command": true with ⌘ held. A probe's window
            // is hidden and takes no events through the app, so they are
            // handed to the view that catches them over the tabs and the
            // bookmarks bar (MiddleClick in TabBar.swift), the topmost
            // there that would take them, as its hitTest judges. A left
            // click none takes goes to what is under it, a folder's own
            // tap (its menu), which a hidden window's events never reach:
            // "caught": false says so, and nothing is sent.
            guard Store.testing else { answer(["error": "hit … middle/click only works on a --test run"]); return }
            let flags: NSEvent.ModifierFlags = request["command"] as? Bool == true ? .command : []
            let (down, up): (NSEvent.EventType, NSEvent.EventType) = left ? (.leftMouseDown, .leftMouseUp) : (.otherMouseDown, .otherMouseUp)
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: left ? flags : [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: type == up ? 0 : 1)
            }
            func catcher(in view: NSView) -> MiddleClick.Catch? {
                for sub in view.subviews.reversed() { if let found = catcher(in: sub) { return found } }
                // (An otherMouseDown made here says button 0, so the
                // middle button's is taken as given.)
                guard let view = view as? MiddleClick.Catch, !left || MiddleClick.Catch.takes(event(down), command: view.command)
                else { return nil }
                return view.convert(view.bounds, to: nil).contains(point) ? view : nil
            }
            let before = browser.tabs.count
            guard let target = catcher(in: frame) else {
                if left { answer(["caught": false, "tabsBefore": before, "tabsAfter": before]); return }
                answer(["error": "nothing catches the middle button there"]); return
            }
            if let press = event(down) { left ? target.mouseDown(with: press) : target.otherMouseDown(with: press) }
            if let release = event(up) { left ? target.mouseUp(with: release) : target.otherMouseUp(with: release) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                answer(["caught": true, "tabsBefore": before, "tabsAfter": browser.tabs.count])
            }
            return
        }
        if let dx = request["drag"] as? Double {
            // A press there dragged `dx` points to the right and let go,
            // handed to the view under it, as `double` is. Never to a
            // strip: its drag is the system's own window drag, which
            // follows the real pointer (idea 928's probe asks the page's).
            guard Store.testing else { answer(["error": "hit … drag only works on a --test run"]); return }
            guard let hit, !(hit is DragStrip.Strip) else { answer(["error": "a drag there would move the window", "view": "Strip"]); return }
            let before = window.frame
            func event(_ type: NSEvent.EventType, _ at: NSPoint) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                   pressure: type == .leftMouseUp ? 0 : 1)
            }
            if let down = event(.leftMouseDown, point) { hit.mouseDown(with: down) }
            for step in 1...8 {
                let at = NSPoint(x: point.x + dx * Double(step) / 8, y: point.y)
                if let drag = event(.leftMouseDragged, at) { hit.mouseDragged(with: drag) }
            }
            if let up = event(.leftMouseUp, NSPoint(x: point.x + dx, y: point.y)) { hit.mouseUp(with: up) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                answer(["view": String("\(type(of: hit))".prefix(60)), "moved": window.frame.origin != before.origin])
            }
            return
        }
        if request["double"] as? Bool == true {
            // A double-click there, handed to the view under it — through
            // the window it would never arrive, the probe being in the
            // back. On a test run only, and meant for a probe started
            // hidden, where the window changing size shows on no screen.
            guard Store.testing else { answer(["error": "hit … double only works on a --test run"]); return }
            let before = window.frame
            func event(_ type: NSEvent.EventType, _ clicks: Int) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                                   pressure: type == .leftMouseUp ? 0 : 1)
            }
            if let strip = hit as? DragStrip.Strip {
                strip.performDoubleClick(at: strip.convert(point, from: nil))
            } else {
                for clicks in [1, 2] {
                    if let down = event(.leftMouseDown, clicks) { hit?.mouseDown(with: down) }
                    if let up = event(.leftMouseUp, clicks) { hit?.mouseUp(with: up) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                let after = window.frame
                answer(["view": hit.map { String("\(type(of: $0))".prefix(60)) } ?? "",
                        "before": [Int(before.width), Int(before.height)], "after": [Int(after.width), Int(after.height)],
                        "zoomed": window.isZoomed])
            }
            return
        }
        let wasMovable = window.isMovable
        let hover = DragStrip.hover(window, at: point)
        answer([
            "view": hit.map { String("\(type(of: $0))".prefix(60)) } ?? "",
            "canMoveWindow": hit?.mouseDownCanMoveWindow ?? false,
            "windowMovable": wasMovable,
            "titleBar": y <= Double(window.frame.height - window.contentLayoutRect.height),
            // Whether the window is movable with the pointer resting
            // there, as window managers find it (idea 744).
            "movableHovered": hover.movable,
            // And whether AppKit would then carry it off on a single
            // press there, by its own rule (idea 935).
            "titleDragHovered": hover.title ?? NSNull(),
        ])
    }

    func addressField(in browser: Browser) {
        let answer = channel.send
        // Text put into the address field the way a paste puts it — the
        // whole of it replacing what is selected — or typed a character
        // at a time, each timed from the moment it goes in to the moment
        // the run loop next rests: the list worked out, SwiftUI's update
        // and Core Animation's commit included. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "field only works on a --test run — it would type into your browser"]); return }
        guard let text = request["text"] as? String, !text.isEmpty else { answer(["error": "field needs some text"]); return }
        let pieces = request["type"] as? Bool == true ? text.map(String.init) : [text]
        if browser.fieldShowing { browser.askFocus() } else { browser.edit() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard let field = Bench.addressField(in: (browser.window ?? browser.windows.frontWindow)?.contentView),
                  let editor = field.currentEditor() as? NSTextView
            else { answer(["error": "the address field has no editor"]); return }
            var times: [[Double]] = []
            @MainActor func next(_ index: Int) {
                guard index < pieces.count else {
                    var out: [String: Any] = ["field": field.stringValue, "typed": browser.typed, "offers": browser.offers.map(\.key), "ms": times]
                    guard request["go"] as? Bool == true, let tab = browser.active else { answer(out); return }
                    // Then Return, as the field's own delegate takes it:
                    // how long until WebKit is loading the page.
                    out["viewWasBuilt"] = tab.built != nil
                    let start = CACurrentMediaTime()
                    var loading: Double?
                    let watch = tab.nav.$loading.first(where: { $0 }).sink { _ in loading = (CACurrentMediaTime() - start) * 1000 }
                    // When Return went, on the clock a page's
                    // performance.timeOrigin is on (Tests/mem_at_rest.py).
                    out["submittedAt"] = Date().timeIntervalSince1970 * 1000
                    browser.submit()
                    out["returned"] = (CACurrentMediaTime() - start) * 1000
                    channel.keep(Bench.whenResting(since: start).sink { rested in
                        out["rested"] = rested
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            watch.cancel()
                            out["loading"] = loading ?? -1
                            answer(out)
                        }
                    })
                    return
                }
                let start = CACurrentMediaTime()
                editor.insertText(pieces[index], replacementRange: NSRange(location: NSNotFound, length: 0))
                let inserted = (CACurrentMediaTime() - start) * 1000
                channel.keep(Bench.whenResting(since: start).sink { rested in
                    times.append([inserted, rested])
                    DispatchQueue.main.async { next(index + 1) }
                })
            }
            next(0)
        }
    }

    func tabSwitcher(in browser: Browser, windows registry: Browsers) {
        let answer = channel.send
        // The ⌃Tab switcher as it stands: up or not, the pick, and where
        // the panel and each card are in the window (top-left points).
        let sw = browser.tabSwitcher
        // "keys": Settings › Tabs › Keys in the tab switcher, on or off.
        if let on = request["keys"] as? Bool { browser.prefs.switcherKeys = on }
        // "clickAt": [x, y], a click in the window's top-left points, as
        // the window's own monitor hands it on (Browser.clickTabSwitcher).
        if let at = request["clickAt"] as? [Double], at.count == 2 {
            _ = browser.clickTabSwitcher(at: CGPoint(x: at[0], y: at[1]))
        }
        // A moon (a small window's tab) by its address.
        func short(_ id: Tab.ID?) -> String {
            guard let id else { return "" }
            guard let tab = browser.tabs.first(where: { $0.id == id }) else {
                return registry.littleWindows.holding(id)?.tab.address?.absoluteString ?? ""
            }
            return Bench.short(tab)
        }
        func box(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map { Double($0) } }
        answer([
            "visible": sw.visible, "selected": short(sw.selectedID),
            "candidates": sw.candidates.map { short($0) },
            "moons": sw.moons.map { registry.littleWindows.holding($0)?.tab.address?.absoluteString ?? "" },
            "muted": (browser.tabs + registry.littleWindows.all.map(\.tab)).filter(\.muted).map { short($0.id) },
            "panel": box(sw.panelFrame),
            "cards": Dictionary(sw.cardFrames.map { (short($0.key), box($0.value)) }, uniquingKeysWith: { a, _ in a }),
            "closes": Dictionary(sw.closeFrames.map { (short($0.key), box($0.value)) }, uniquingKeysWith: { a, _ in a }),
            "active": short(browser.activeID),
        ])
    }
}

/// The pages' frames as they change, for the bench's `layouts`: one entry per
/// change, the first being where they were.
@MainActor
private final class LayoutRecord {
    weak var browser: Browser?
    private(set) var seen: [[String: Any]] = []
    private var last: [String: [Int]]?
    private let began = CACurrentMediaTime()
    private var timer: Timer?
    private var observer: CFRunLoopObserver?

    init(browser: Browser) { self.browser = browser }

    func look() {
        guard let browser, let window = browser.window else { return }
        var now: [String: [Int]] = [:]
        for tab in browser.tabs {
            guard let web = tab.built, web.window === window, !web.isHiddenOrHasHiddenAncestor else { continue }
            let r = web.convert(web.bounds, to: nil)
            now[Bench.short(tab)] = [Int(r.minX.rounded()), Int((window.frame.height - r.maxY).rounded()),
                                     Int(r.width.rounded()), Int(r.height.rounded())]
        }
        guard now != last else { return }
        last = now
        seen.append(["ms": Int((CACurrentMediaTime() - began) * 1000), "pages": now])
    }

    func start() {
        let timer = Timer(timeInterval: 0.004, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // After everything else in the turn, Core Animation's commit included.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.look() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    func stop() {
        look()
        timer?.invalidate()
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    }
}
