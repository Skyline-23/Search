import AppKit
import Combine
import SwiftUI
import WebKit

extension Bench.Invocation {
    func menus(in browser: Browser) {
        let answer = channel.send
        // Every menu of the menu bar, by title, after SwiftUI has filled
        // it — and whether the AI add-on counts as on. Reads only.
        guard Store.testing else { answer(["error": "menus only works on a --test run"]); return }
        var menus: [String: [String]] = [:]
        // Items that put a window in full screen, wherever they are,
        // with their keys and action (#1176). Read, never pressed.
        var fullScreen: [[String: Any]] = []
        for item in NSApp.mainMenu?.items ?? [] {
            guard let menu = item.submenu else { continue }
            menu.delegate?.menuNeedsUpdate?(menu)
            menus[item.title] = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)
            // A submenu's own items too, as "View › Side Panel" (#2681).
            for entry in menu.items where !entry.isHidden {
                guard let sub = entry.submenu else { continue }
                sub.delegate?.menuNeedsUpdate?(sub)
                menus["\(item.title) › \(entry.title)"] = sub.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)
            }
            for entry in menu.items where entry.action == #selector(NSWindow.toggleFullScreen(_:))
                || (entry.keyEquivalent == "f" && entry.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == [.control, .command]) {
                fullScreen.append(["menu": item.title, "title": entry.title, "key": entry.keyEquivalent,
                                   "control": entry.keyEquivalentModifierMask.contains(.control),
                                   "command": entry.keyEquivalentModifierMask.contains(.command),
                                   "action": entry.action.map(NSStringFromSelector) ?? "",
                                   "hidden": entry.isHidden, "enabled": entry.isEnabled])
            }
        }
        answer(["menus": menus, "fullScreenItems": fullScreen, "ai": browser.prefs.ai, "shipped": AI.shipped,
                "settingsPages": SettingsPanel.Page.allCases.filter { $0 != .ai || AI.shipped }.map(\.rawValue),
                "settingsPage": browser.settingsPage.rawValue])
    }

    func checkText(in browser: Browser) {
        let answer = channel.send
        // Text replacement, smart quotes and smart dashes: what the Mac
        // says, what the page's view says, and Edit › Substitutions as it
        // would open, with its ticks. toggle NAME: the menu's own action,
        // which writes WebKit's default in the app's standard domain —
        // the real Search's, for a probe of the real app — so only in a
        // copy under a bundle id of its own (Tests/text_replacement.py).
        guard Store.testing else { answer(["error": "textcheck only works on a --test run"]); return }
        let web = Bench.find(request, in: browser)?.built ?? browser.active?.built
        if let name = request["toggle"] as? String {
            guard Store.ownContainer else {
                answer(["error": "textcheck toggle only works in a copy under its own bundle id — it would switch the real Search's setting"])
                return
            }
            if name == "autocorrect" {
                // Edit › Spelling and Grammar › Correct Spelling
                // Automatically, as its Toggle sets it.
                browser.prefs.autocorrect.toggle()
            } else if name == "predictions" {
                // Edit › Spelling and Grammar › Show Inline Predictions.
                browser.prefs.inlinePredictions.toggle()
            } else {
                guard let kind = Substitution(rawValue: name) else {
                    answer(["error": "toggle quotes|dashes|replacement|autocorrect|predictions"]); return
                }
                browser.toggleSubstitution(kind, in: web)
            }
        }
        // The menu bar is drawn again a moment after the browser changes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            var mac: [String: Bool] = [:], page: [String: Bool] = [:], kept: [String: Any] = [:]
            let domain = browser.prefs.store.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
            for kind in Substitution.allCases {
                mac[kind.rawValue] = kind.mac
                page[kind.rawValue] = browser.prefs.substitutions.isOn(kind, in: web)
                kept[kind.rawValue] = domain[kind.key] ?? NSNull()
            }
            var items: [[String: Any]] = []
            if let edit = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu {
                edit.delegate?.menuNeedsUpdate?(edit)
                if let sub = edit.items.first(where: { $0.title == "Substitutions" })?.submenu {
                    sub.delegate?.menuNeedsUpdate?(sub)
                    items = sub.items.filter { !$0.isSeparatorItem && !$0.isHidden }
                        .map { ["title": $0.title, "on": $0.state == .on] }
                }
            }
            // Autocorrect: WebKit's own answer, as it ticks a menu item —
            // only given while a field has the caret — the default it
            // keeps, the setting, and the Spelling and Grammar tick.
            let correct = NSMenuItem(title: "", action: NSSelectorFromString("toggleAutomaticSpellingCorrection:"), keyEquivalent: "")
            let field = web.map { $0.validateUserInterfaceItem(correct) } ?? false
            var tick: Any = NSNull()
            if let edit = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu,
               let spelling = edit.items.first(where: { $0.title == "Spelling and Grammar" })?.submenu {
                spelling.delegate?.menuNeedsUpdate?(spelling)
                if let item = spelling.items.first(where: { $0.title == "Correct Spelling Automatically" }) {
                    tick = item.state == .on
                }
            }
            let autocorrect: [String: Any] = [
                "page": field ? correct.state == .on : NSNull(),
                "kept": domain[MacTextPreferences.autocorrectKey] ?? NSNull(),
                "setting": browser.prefs.autocorrect, "menu": tick,
            ]
            // Inline predictions: whether the page's view would show one
            // at the caret now (WebKit asks AppKit), the default kept,
            // the setting, the menu's tick.
            var shows: Any = NSNull()
            let allows = NSSelectorFromString("_allowsInlinePredictions")
            if let web, web.responds(to: allows) {
                typealias Ask = @convention(c) (AnyObject, Selector) -> Bool
                shows = unsafeBitCast(web.method(for: allows), to: Ask.self)(web, allows)
            }
            var predictsTick: Any = NSNull()
            if let edit = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu,
               let item = edit.items.first(where: { $0.title == "Spelling and Grammar" })?.submenu?
                   .items.first(where: { $0.title == "Show Inline Predictions" }) {
                predictsTick = item.state == .on
            }
            let predictions: [String: Any] = [
                "page": shows, "kept": domain[MacTextPreferences.inlinePredictionsKey] ?? NSNull(),
                "setting": browser.prefs.inlinePredictions, "menu": predictsTick,
            ]
            answer(["mac": mac, "page": page, "kept": kept, "menu": items, "web": web != nil,
                    "autocorrect": autocorrect, "predictions": predictions])
        }
    }

    func menu(in browser: Browser) {
        let answer = channel.send
        // The Bookmarks menu as it is about to open: the menu bar
        // told it is being tracked, SwiftUI's own update run on it, its
        // first folder opened — then what each holds. Only on a
        // SEARCH_PROBE run; nothing is drawn.
        guard Store.testing else { answer(["error": "menu only works on a --test run"]); return }
        guard let main = NSApp.mainMenu, let menu = main.items.first(where: { $0.title == "Bookmarks" })?.submenu
        else { answer(["error": "no Bookmarks menu"]); return }
        // "peek": only what is in it now, nothing opened or filled — to
        // see what an update while it is open left of the bookmarks.
        // "shown"/"hidden": the menu told it opened or closed, as tracking would.
        if request["shown"] as? Bool == true {
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: main)
            menu.delegate?.menuWillOpen?(menu)
        }
        if request["swiftui"] as? Bool == true { browser.windows.bookmarkMenu.swiftUIUpdate() }
        if request["hidden"] as? Bool == true {
            menu.delegate?.menuDidClose?(menu)
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: main)
        }
        if request["peek"] as? Bool == true {
            answer(["ours": browser.windows.bookmarkMenu.count, "items": menu.items.count])
            return
        }
        let before = menu.items.count
        let wrapped = menu.delegate.map { "\(type(of: $0))" } ?? "none"
        let start = CACurrentMediaTime()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: main)
        let filled = (CACurrentMediaTime() - start) * 1000
        menu.delegate?.menuNeedsUpdate?(menu)
        let folder = menu.items.first { $0.submenu != nil && $0.tag != 0 }?.submenu
        if let folder { folder.delegate?.menuNeedsUpdate?(folder) }
        // "open": the first bookmark in that folder picked, as a click would.
        if request["open"] as? Bool == true, let folder,
           let index = folder.items.firstIndex(where: { $0.representedObject is URL }) {
            folder.performActionForItem(at: index)
        }
        answer(["delegate": wrapped, "before": before, "after": menu.items.count, "ours": browser.windows.bookmarkMenu.count, "fillMs": filled,
                "titles": menu.items.prefix(8).map { $0.isSeparatorItem ? "—" : $0.title },
                "firstFolder": folder?.items.prefix(4).map(\.title) ?? [],
                "firstFolderImages": folder?.items.prefix(4).map { $0.image != nil } ?? [],
                "active": browser.active?.address?.absoluteString ?? ""])
    }

    func keyEquivalent(in browser: Browser) {
        let answer = channel.send
        // A ⌘ shortcut pressed while the page has the keyboard, put
        // through the app's key handling and then to the page's view, as
        // AppKit does with a key window — which a hidden probe hasn't.
        // Reports what Search did and what the page saw. Only on a
        // SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "keyeq only works on a --test run"]); return }
        guard let tab = browser.active, let web = tab.built, let window = web.window,
              let chars = request["chars"] as? String, let code = request["code"] as? Int
        else { answer(["error": "keyeq needs a loaded tab, the characters and the key code"]); return }
        var flags: NSEvent.ModifierFlags = [.command]
        if (request["mods"] as? [String] ?? []).contains("shift") { flags.insert(.shift) }
        window.makeFirstResponder(web)
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code)
        ) else { answer(["error": "no event"]); return }
        let before = (finding: browser.finding, summoning: browser.editing, folded: browser.folded)
        var firstPass = "search"
        if browser.windows.commands.keys(for: browser)?.shortcut(event) != nil {
            firstPass = "page"
            _ = web.performKeyEquivalent(with: event)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            web.evaluateJavaScript("JSON.stringify(window.__keys || [])") { seen, _ in
                answer(["firstPass": firstPass, "pageSaw": seen as? String ?? "",
                        "finding": [before.finding, browser.finding], "fieldUp": [before.summoning, browser.editing],
                        "folded": [before.folded, browser.folded]])
            }
        }
    }

    func launcher(in browser: Browser, windows registry: Browsers) {
        let answer = channel.send
        // The address field from any app (Launcher.swift), in its model
        // alone: on a run the bench drives the key is never asked of
        // macOS and the panel never shown. "fire" is the key pressed.
        guard Store.testing else { answer(["error": "launcher only works on a --test run"]); return }
        let launcher = browser.windows.launcher
        let prefs = browser.prefs
        switch request["action"] as? String ?? "state" {
        case "on": prefs.launcher = request["on"] as? Bool ?? true
        // ⇧⌘Space, as Settings offers it, or "none".
        case "key": prefs.launcherKey = (request["key"] as? String) == "none" ? nil : .suggested
        case "fire": launcher.toggle()
        // Return to a small window (Settings › From any app).
        case "little": prefs.launcherLittle = request["on"] as? Bool ?? true
        case "type": launcher.type(request["text"] as? String ?? "")
        case "pick": launcher.picked = request["index"] as? Int
        case "submit": launcher.submit()
        case "escape": launcher.dismiss()
        case "state": break
        default:
            answer(["error": "launcher takes on, key, little, fire, type, pick, submit, escape or state"])
            return
        }
        // A turn later, once the switch's and the key's sinks have run.
        DispatchQueue.main.async {
            let front = registry.front ?? browser
            answer([
                "on": prefs.launcher,
                "key": prefs.launcherKey?.combo.display ?? "",
                "little": prefs.launcherLittle,
                "littles": registry.littleWindows.all.map { $0.tab.address?.absoluteString ?? "" },
                "wants": launcher.wants,
                "registered": launcher.registered,
                "up": launcher.up,
                "typed": launcher.typed,
                "offers": launcher.offers.map { ["url": $0.url.absoluteString, "open": $0.tab != nil, "kind": "\($0.kind)"] },
                // The window's own field, which the launcher's never shows in.
                "editing": front.editing,
                "windows": registry.all.filter { $0.isOpen && !$0.isPopup }.count,
                "tabs": front.tabs.map { ["id": Bench.short($0), "address": $0.address?.absoluteString ?? "", "private": $0.shy] },
                "active": front.active.map { Bench.short($0) } ?? "",
            ])
        }
    }

    func chooser(in browser: Browser) {
        let answer = channel.send
        // The panel that asks which space a link opens in
        // (LinkChooserPanel.swift), in its controller alone: on a test
        // run it is never shown. "shown" is a link waiting there.
        guard Store.testing else { answer(["error": "chooser only works on a --test run"]); return }
        let chooser = browser.windows.linkChooser
        switch request["action"] as? String ?? "look" {
        case "ask":
            guard let text = request["url"] as? String, let url = URL(string: text) else { answer(["error": "ask needs a url"]); return }
            chooser.ask(url, sender: nil)
        case "key":
            // A key down as the panel's monitor hands it over: "flags"
            // held ("cmd", or the "numericPad" and "function" an arrow's
            // event carries), "chars" what it types, "repeat" held down.
            guard let code = (request["code"] as? Int).flatMap(UInt16.init(exactly:)) else { answer(["error": "key needs a code"]); return }
            let named: [String: NSEvent.ModifierFlags] = [
                "cmd": .command, "shift": .shift, "ctrl": .control, "opt": .option,
                "numericPad": .numericPad, "function": .function,
            ]
            let names = request["flags"] as? [String] ?? []
            let held = names.compactMap { named[$0] }
            guard held.count == names.count else { answer(["error": "flags are cmd, shift, ctrl, opt, numericPad or function"]); return }
            let flags = NSEvent.ModifierFlags(held)
            let chars = request["chars"] as? String ?? ""
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: request["repeat"] as? Bool == true, keyCode: code
            ) else { answer(["error": "no event"]); return }
            chooser.key(event)
        case "look": break
        default:
            answer(["error": "chooser takes ask, key or look"])
            return
        }
        answer([
            "shown": chooser.link != nil,
            "url": chooser.link.map { $0.absoluteString as Any } ?? NSNull(),
            "title": chooser.title,
            "address": chooser.address,
            "rows": chooser.rows.enumerated().map { index, row in
                ["name": row.name, "digit": row.digit.map { $0 as Any } ?? NSNull(), "picked": index == chooser.marked] as [String: Any]
            },
            "always": chooser.always,
            "alwaysShown": chooser.alwaysShown,
            "gone": chooser.gone,
            "queued": chooser.queued,
        ])
    }

    func space(in browser: Browser) {
        let answer = channel.send
        // The spaces, and switching between them, for a test of what a
        // space keeps apart. Test runs only: it moves your tabs about.
        guard Store.testing else { answer(["error": "space only works on a --test run"]); return }
        switch request["action"] as? String ?? "" {
        case "new": browser.addSpace(named: request["name"] as? String ?? "Test", sharesSignIns: request["fresh"] as? Bool != true)
        case "go": browser.switchSpace(index: (request["index"] as? Int ?? 1) - 1)
        case "delete": browser.deleteSpace(browser.spaceID)
        case "tofolder":
            // Convert to Folder… on the space on screen, as its menus ask it.
            browser.askFolderFromSpace(browser.spaceID)
        case "fromfolder":
            // A top-level bookmarks folder's Convert to Space…, by its name:
            // the question, then the card. "create" or "cancel" next.
            guard let folder = browser.bookmarks.roots.first(where: { $0.isFolder && $0.title == request["name"] as? String }) else {
                answer(["error": "no such folder"]); return
            }
            browser.askSpaceFromFolder(folder)
        case "create":
            // The card's Create, with the name it holds.
            guard browser.makingSpace else { answer(["error": "no card for a new space"]); return }
            browser.addSpace(named: request["name"] as? String ?? "Test", icon: browser.freeIcon)
        case "cancel":
            // The card's Cancel, back the way it came.
            guard browser.makingSpace else { answer(["error": "no card for a new space"]); return }
            browser.cancelSpaceCreation()
            let back = browser.spaces.firstIndex { $0.id == browser.spaceID } ?? 0
            browser.windows.swipes.slide(browser, to: back, from: browser.spaces.count)
        case "swipe":
            // Two fingers sideways over the column, as the swipe reads
            // them — the trackpad's own events can't reach a probe in the back.
            let dx = request["dx"] as? Double ?? -120
            browser.windows.swipes.start(for: browser)
            browser.windows.swipes.began()
            for _ in 0..<12 { browser.windows.swipes.moved(along: dx / 12) }
            browser.windows.swipes.ended()
        case "hold":
            // The fingers down and DX along, not yet let go — for a look
            // at the column mid-swipe.
            let dx = request["dx"] as? Double ?? -120
            browser.windows.swipes.start(for: browser)
            browser.windows.swipes.began()
            for _ in 0..<12 { browser.windows.swipes.moved(along: dx / 12) }
        case "release":
            browser.windows.swipes.ended()
        case "move":
            if let index = request["index"] as? Int { browser.moveSpace(browser.spaceID, to: index - 1) }
        case "signins":
            // Sign-ins › Signed In with Your Other Spaces / Signed Out,
            // with Its Own Cookies, as the space's menu chooses them.
            if let shared = request["shared"] as? Bool { browser.setSpaceSignIns(browser.spaceID, to: shared) }
        case "colour":
            // The space on screen's colour, by index into Spaces.colours.
            browser.setSpaceColour(browser.spaceID, to: request["colour"] as? Int ?? 0)
        case "pick":
            // A choice in the Colour… picker, by what it is called there:
            // None, a colour, a ready-made gradient, or Custom.
            let name = request["choice"] as? String ?? ""
            let choice: SpaceLookChoice? = name == "None" ? SpaceLookChoice.none
                : name == "Custom" ? .custom
                : Spaces.colourNames.firstIndex(of: name).map(SpaceLookChoice.colour)
                ?? SpaceGradient.presets.firstIndex { $0.name == name }.map(SpaceLookChoice.preset)
            guard let choice else { answer(["error": "no choice “\(name)” in the picker"]); return }
            browser.chooseLook(browser.spaceID, choice)
        case "restore":
            // Escape in the picker: the look as it was, given as colour,
            // gradient and strength.
            let colours = request["colours"] as? [String] ?? []
            browser.restoreLook(browser.spaceID, colour: request["colour"] as? Int ?? 0,
                                gradient: colours.isEmpty ? nil : SpaceGradient(colours: colours),
                                strength: (request["strength"] as? String).flatMap(SpaceStrength.init(rawValue:)))
        case "strength":
            // The picker's Strength: subtle, rich or vivid.
            let name = request["strength"] as? String ?? ""
            guard let strength = SpaceStrength(rawValue: name) else { answer(["error": "no strength “\(name)”"]); return }
            browser.setSpaceStrength(browser.spaceID, to: strength)
        case "gradient":
            // The space on screen's gradient, as the editor sets it:
            // colours ("#RRGGBB"), angle and grain; no colours removes it.
            let colours = request["colours"] as? [String] ?? []
            browser.setSpaceGradient(browser.spaceID, to: colours.isEmpty ? nil : SpaceGradient(
                colours: colours, angle: request["angle"] as? Double ?? SpaceGradient.defaultAngle,
                grain: request["grain"] as? Bool ?? false))
        case "menu":
            // A space chosen from the space's menu, by its title, as a click would.
            let menu = SpaceMenu.menu(for: browser)
            guard let at = menu.items.firstIndex(where: { $0.title == request["title"] as? String && $0.action != nil }) else {
                answer(["error": "no such space in the menu"]); return
            }
            menu.performActionForItem(at: at)
        default: break
        }
        let out: [String: Any] = [
            // The space's menu as it would open: section headers and spaces,
            // with their ⌃ keys and the one ticked.
            "menu": SpaceMenu.menu(for: browser).items.map { item -> [String: Any] in
                ["title": item.title, "header": item.isSectionHeader, "key": item.keyEquivalent, "on": item.state == .on,
                 "enabled": item.isEnabled, "submenu": item.submenu?.items.map(\.title) ?? []]
            },
            "every": browser.everySpace.map(\.name),
            "on": browser.prefs.usesSpaces,
            "orderKept": browser.defaults.bool(forKey: "spaces.orderKept"),
            "current": browser.space.name,
            "fromFolder": browser.spaceFromFolder?.title ?? "",
            "home": browser.homeSpaceID.uuidString,
            "spaces": browser.spaces.map { ["name": $0.name, "id": $0.id.uuidString, "downloads": $0.downloads ?? "", "shared": $0.sharesSignIns == true, "own": browser.directory.ownsStore($0.id)] },
            "parked": browser.parked.map { [$0.key.uuidString: $0.value.tabs.count] },
            // Another profile's space past either end, as a swipe draws
            // it (PeekBeyond), read again now as a stroke would.
            "beyond": { () -> [String: Any] in
                browser.lookBeyond()
                var out: [String: Any] = [:]
                for step in [-1, 1] {
                    guard let page = browser.beyondPage(step) else { continue }
                    out[String(step)] = ["space": page.space.name, "live": page.live,
                                         "tabs": page.row.tabs.map { $0.address?.absoluteString ?? "" }]
                }
                return out
            }(),
            "swipeAt": Double(browser.spaceSwipe),
            // The colour between two spaces as the rows go (WashMix):
            // each look by name ("None", a colour, or "Gradient"), and
            // how far from the one to the other.
            "mix": { () -> Any in
                guard let now = browser.spaceMotion.washMix.now else { return "" }
                func name(_ look: SpaceLook?) -> String {
                    switch look {
                    case .colour(let colour)?: return Spaces.colourNames.indices.contains(colour) ? Spaces.colourNames[colour] : "\(colour)"
                    case .gradient?: return "Gradient"
                    case nil: return "None"
                    }
                }
                return ["from": name(now.from), "toward": name(now.toward), "amount": Double(now.amount)] as [String: Any]
            }(),
            "tabs": browser.tabs.count,
            "making": browser.makingSpace,
            // The colour the chrome is washed with, by name; "" for none.
            "wash": browser.washColour.map { Spaces.colourNames[$0] } ?? (browser.wash == nil ? "" : "Gradient"),
            // The gradient the chrome is washed with, as drawn: its
            // colours held to the wash's band, its angle and grain.
            "gradient": { () -> Any in
                guard case .gradient(let gradient)? = browser.wash else { return "" }
                return ["colours": gradient.drawn.map(\.hex), "angle": gradient.angle, "grain": gradient.grain,
                        "stops": gradient.stops().count] as [String: Any]
            }(),
            // How strongly the chrome is washed, and with what, as drawn
            // in a light and a dark window: the opacity and the colours
            // toned for it (a gradient's ends, or the one colour).
            "strength": browser.washStrength.rawValue,
            "toned": { () -> Any in
                let strength = browser.washStrength, look = browser.wash
                func toned(_ dark: Bool) -> [String] {
                    switch look {
                    case .gradient(let gradient)?: return gradient.drawn.map { strength.tone($0, dark: dark).hex }
                    case .colour(let colour)?:
                        guard let c = NSColor(Spaces.colours[colour]).usingColorSpace(.sRGB) else { return [] }
                        return [strength.tone(OKLab(r: c.redComponent, g: c.greenComponent, b: c.blueComponent), dark: dark).hex]
                    case nil: return []
                    }
                }
                guard look != nil else { return "" }
                return ["light": ["opacity": strength.opacity(dark: false), "colours": toned(false)],
                        "dark": ["opacity": strength.opacity(dark: true), "colours": toned(true)]]
            }(),
            // Each space's own colour and gradient, as kept.
            "looks": browser.spaces.map { space -> [String: Any] in
                ["name": space.name, "colour": space.colour, "gradient": space.gradient?.colours ?? [],
                 "strength": space.washStrength.rawValue]
            },
            // The Colour… picker as it would open on the space on screen
            // (SpaceLookPicker): what is ringed and the preview's name.
            "picker": { () -> [String: Any] in
                let kind: String, ringed: String
                switch browser.space.lookChoice {
                case .none: (kind, ringed) = ("none", "None")
                case .colour(let colour): (kind, ringed) = ("colour", Spaces.colourNames[colour])
                case .preset(let at): (kind, ringed) = ("gradient", SpaceGradient.presets[at].name)
                case .custom: (kind, ringed) = ("custom", "")
                }
                return ["kind": kind, "ringed": ringed, "preview": browser.space.lookName,
                        "strength": browser.space.washStrength.name, "strengths": SpaceStrength.allCases.map(\.name),
                        "colours": ["None"] + Spaces.colourNames.dropFirst(), "presets": SpaceGradient.presets.map(\.name)]
            }(),
            "swipe": Double(browser.spaceSwipe),
            // Each space off screen as a swipe draws it passing by
            // (Parked.drawn): its groups, folded or not, and their tabs.
            // And its pins, each the page that comes in with the space
            // when the same tab is used across spaces (arrivingRow), with
            // what its square draws of it: dimmed asleep, and its count.
            "drawn": Dictionary(uniqueKeysWithValues: browser.parked.keys.map { id in
                let row = browser.arrivingRow(id)
                let (groups, loose) = row.drawn(groupsOn: browser.prefs.usesTabGroups, splitView: browser.prefs.splitView)
                return (browser.spaces.first { $0.id == id }?.name ?? id.uuidString, [
                    "pins": row.tabs.filter { $0.pin != nil }.map {
                        ["id": Bench.short($0), "asleep": $0.asleep, "unread": $0.unread ?? ""] as [String: Any]
                    },
                    "groups": groups.map { ["name": $0.group.name, "collapsed": $0.group.collapsed,
                                            "tabs": $0.tabs.map(Bench.short)] as [String: Any] },
                    "loose": loose.map(Bench.short),
                    "active": row.active.map { id in row.tabs.first { $0.id == id }.map(Bench.short) ?? "" } ?? "",
                ] as [String: Any])
            }),
            "pages": browser.pageServices.views.allObjects.map { $0.configuration.websiteDataStore.identifier?.uuidString ?? "default" },
        ]
        // And the stores WebKit keeps by identifier, a moment later —
        // what a deleted space should have taken with it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            WKWebsiteDataStore.fetchAllDataStoreIdentifiers { ids in
                // What is still in the stores of deleted spaces — none, if deleting emptied them.
                let erasing = (browser.defaults.stringArray(forKey: "spaces.erasing") ?? []).compactMap(UUID.init)
                guard request["records"] as? Bool == true, !erasing.isEmpty else {
                    answer(out.merging(["stores": ids.map(\.uuidString)]) { a, _ in a })
                    return
                }
                Task { @MainActor in
                    var left: [String: [String]] = [:]
                    for id in erasing where ids.contains(id) {
                        let records = await WKWebsiteDataStore(forIdentifier: id)
                            .dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
                        left[id.uuidString] = records.map { "\($0.displayName): \($0.dataTypes.sorted().joined(separator: ","))" }
                    }
                    answer(out.merging(["stores": ids.map(\.uuidString), "erasingRecords": left]) { a, _ in a })
                }
            }
        }
    }
}
