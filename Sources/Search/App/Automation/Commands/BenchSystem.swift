import AppKit
import Combine
import SwiftUI
import WebKit

extension Bench.Invocation {
    func agents(in browser: Browser) {
        let answer = channel.send
        // Coding agents (AgentControl): what is connected and asked, and
        // the prompt answered as its buttons would. Only on a SEARCH_PROBE
        // run: on yours, only your click answers it.
        guard Store.testing else { answer(["error": "agents only works on a --test run"]); return }
        let agents = browser.automation.agents
        switch request["action"] as? String ?? "state" {
        case "allow": agents.answerForTest(allow: true, seesTabs: request["tabs"] as? Bool ?? false,
                                           always: request["always"] as? Bool ?? false,
                                           simulate: request["simulate"] as? Bool ?? false)
        // Remembered agents (AgentTrust), in this world's own keychain
        // item: listed; one remembered by a requirement given here, for
        // a launcher a harness can't have signed; forgotten.
        case "trusted": break
        case "trust":
            // "agedDays": granted that many days ago, to see it run out.
            let added = Date().addingTimeInterval(-86_400 * (request["agedDays"] as? Double ?? 0))
            let ok = agents.trust.rememberSimulated(client: request["client"] as? String ?? "",
                                                         requirement: request["requirement"] as? String ?? "",
                                                         added: added)
            guard ok else { answer(["error": "nothing remembered: this build has nowhere safe to keep it"]); return }
        case "forget":
            if let client = request["client"] as? String {
                for entry in agents.trust.remembered where entry.client == client { agents.trust.forget(entry.id) }
            } else {
                agents.trust.forgetAll()
            }
        // Idle and letting go sooner, in seconds.
        case "idle":
            agents.idleForTest = request["after"] as? Double
            agents.letGoForTest = request["letGo"] as? Double
        // "all": Don't Allow All.
        case "deny": agents.answerForTest(allow: false, seesTabs: false, all: request["all"] as? Bool ?? false)
        // The question's Allow pressed with no click behind it, as
        // Accessibility would press it: ignored.
        case "press": if let session = agents.asking { agents.answer(session, allow: true, event: nil) }
        // A click made on one of the question's controls ("allow",
        // "deny", "tabs"), or beside it, now or stamped from before the
        // question was up: only a fresh one on the control counts.
        // A hidden probe's window is laid out on demand: the question
        // drawn, so its controls are there to be clicked.
        case "draw": browser.window?.contentView?.layoutSubtreeIfNeeded()
        case "click":
            let which = request["on"] as? String ?? "allow"
            let made = agents.madeClick(on: which, inside: request["outside"] as? Bool != true,
                                        stale: request["stale"] as? Bool == true)
            guard let made, let session = agents.asking else { answer(["error": "the question isn't drawn"]); return }
            switch which {
            case "tabs": agents.toggleTabs(event: made)
            case "always": agents.toggleAlways(event: made)
            default: agents.answer(session, allow: which == "allow", all: which == "denyAll", event: made)
            }
        // Every agent's Stop, as File › Stop Agent; with "client", that
        // one's alone, as its card's.
        case "stop":
            if let client = request["client"] as? String {
                guard let one = agents.sessions.first(where: { $0.client == client }) else {
                    answer(["error": "no agent \(client)"]); return
                }
                agents.stopSession(one)
            } else {
                agents.stopSession()
            }
        // The switch in Settings turned off, as its click would.
        case "off": browser.prefs.agents = false
        default: break
        }
        var out = agents.state
        out["usable"] = agents.trust.usable
        out["trusted"] = agents.trust.remembered.map { ["client": $0.client, "requirement": $0.requirement,
                                                             "team": $0.team, "suspended": $0.suspended ?? false,
                                                             "expires": $0.expires.timeIntervalSince1970,
                                                             "used": $0.used.timeIntervalSince1970] }
        answer(out)
    }

    func agent(in browser: Browser) {
        let answer = channel.send
        // A tab's whole user agent, as another browser's would read, until
        // it is set back with none. Only on a SEARCH_PROBE run: a page
        // answers to it.
        guard Store.testing else { answer(["error": "agent only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        tab.web.customUserAgent = request["ua"] as? String
        answer(["ua": tab.web.customUserAgent ?? ""])
    }

    func downloadRows(in browser: Browser) {
        let answer = channel.send
        // The Downloads panel's current rows and its Completed list, and
        // with "press": RETRY or RESUME, that row's own button, as the
        // panel calls it (Tests/download_retry.py). Only on a test run.
        guard Store.testing else { answer(["error": "downloads-rows only works on a --test run"]); return }
        let entries = browser.fetches.entries
        // The answer the question about a file downloaded before gets
        // (idea 512): "again", "finder", or "cancel".
        if let twice = request["twice"] as? String { browser.pageDialogs.probe?.downloadAgain = twice }
        if let press = request["press"] as? String {
            let index = request["index"] as? Int ?? 0
            guard entries.indices.contains(index) else { answer(["error": "no row \(index)"]); return }
            switch press {
            case "retry": browser.retryDownload(entries[index])
            case "resume": browser.resumeDownload(entries[index])
            default: answer(["error": "press retry or resume"]); return
            }
        }
        answer([
            "rows": browser.fetches.entries.map { entry in
                ["name": entry.name, "state": "\(entry.state)", "canResume": entry.canResume,
                 "canRetry": entry.canRetry, "completed": entry.completedBytes, "total": entry.totalBytes,
                 "error": entry.errorDescription ?? "", "file": entry.destination?.path ?? "",
                 "spotlit": entry.spotlit] as [String: Any]
            },
            "completed": browser.loot.kept.map { ["name": $0.name, "path": $0.path] },
            "started": browser.gauge.started,
            "asked": browser.pageDialogs.probe?.asked ?? [],
            "revealed": browser.pageDialogs.probe?.revealed ?? [],
            "showing": browser.hoarding || browser.downloadsHanging || (browser.sidePanelShown && browser.sidePanel == .downloads),
        ])
    }

    func screenshots(in browser: Browser) {
        let answer = channel.send
        // Screenshots in Downloads (Screenshots.swift): what is watched,
        // whether it was refused. Test runs only, on a folder of the
        // test's (downloads.screenshots.folder), never the Mac's.
        guard Store.testing else { answer(["error": "screenshots only works on a --test run"]); return }
        if let on = request["set"] as? Bool { browser.prefs.screenshotsInDownloads = on }
        answer(["on": browser.prefs.screenshotsInDownloads, "folder": browser.screenshots.folder?.path ?? "",
                "refused": browser.screenshots.refused?.path ?? "",
                "completed": browser.loot.kept.map { ["name": $0.name, "from": $0.from, "path": $0.path] }])
    }

    func phonePrompt(in browser: Browser) {
        let answer = channel.send
        // The iPhone beta's waitlist places (IPhoneAsk.swift). "state":
        // what each place would show now. "help": Help › Search for
        // iPhone…, pressed through the menu. "join EMAIL SPOT": the press
        // the line's Join makes (or, with "news", the card's) (OptInForm.send), to SEARCH_OPTIN_URL —
        // a test run's own server, never the site. "dismiss": Not now.
        // "reset": as on a new install. "path" (+ "spot", "opened"): the
        // line or the card drawn off screen to a PNG.
        guard Store.testing else { answer(["error": "iphoneask only works on a --test run"]); return }
        let store = browser.defaults
        func state() -> [String: Any] {
            let help = NSApp.mainMenu?.items.first { $0.title == "Help" }?.submenu
            if let help { help.delegate?.menuNeedsUpdate?(help) }
            return ["open": IPhoneAsk.open(store), "newTab": IPhoneAsk.newTabShows(in: browser),
                    "since": (store.object(forKey: IPhoneAsk.newTabSinceKey) as? Date)?.timeIntervalSince1970 ?? 0,
                    "dismissed": store.bool(forKey: IPhoneAsk.dismissedKey),
                    "joined": OptIn.joined(store), "beta": OptIn.askedBeta(store),
                    "helpMenu": help?.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title) ?? [],
                    "card": browser.iphoneAsking]
        }
        switch request["action"] as? String ?? "state" {
        case "help":
            guard let help = NSApp.mainMenu?.items.first(where: { $0.title == "Help" })?.submenu,
                  let index = help.items.firstIndex(where: { $0.title == IPhoneAsk.menuTitle }) else {
                answer(["error": "no \(IPhoneAsk.menuTitle) in Help"]); return
            }
            help.performActionForItem(at: index)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { answer(state()) }
        case "join":
            guard let email = request["email"] as? String,
                  let spot = IPhoneAsk.Spot(rawValue: request["spot"] as? String ?? "") else {
                answer(["error": "join needs email and spot (about, help, newTab)"]); return
            }
            guard ProcessInfo.processInfo.environment["SEARCH_OPTIN_URL"] != nil else {
                answer(["error": "join needs SEARCH_OPTIN_URL: never the real list from a test"]); return
            }
            // "news": the card's press instead, the Mac list ("ticked": with the iPhone box).
            let list: OptIn.List = request["news"] as? Bool == true
                ? .news(iPhoneBeta: request["ticked"] as? Bool == true) : .iPhoneBeta
            Task { @MainActor in
                let outcome = await browser.windows.enrollment.submit(email: email, list: list, source: spot.source)
                // A turn later, once the menus have been drawn again.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    var now = state()
                    if case .failure(let failure) = outcome { now["failure"] = failure.line } else { now["sent"] = true }
                    answer(now)
                }
            }
        case "dismiss":
            IPhoneAsk.dismiss(store)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { answer(state()) }
        case "age":
            // The first blank tab's line this many days ago.
            store.set(Date().addingTimeInterval(-86_400 * (request["days"] as? Double ?? 0)), forKey: IPhoneAsk.newTabSinceKey)
            answer(state())
        case "reset":
            for key in [IPhoneAsk.dismissedKey, IPhoneAsk.newTabSinceKey, OptIn.joinedKey, OptIn.betaKey, OptIn.shownKey] { store.removeObject(forKey: key) }
            browser.iphoneAsking = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { answer(state()) }
        case "picture":
            guard let path = request["path"] as? String else { answer(["error": "picture needs a path"]); return }
            let spot = IPhoneAsk.Spot(rawValue: request["spot"] as? String ?? "") ?? .about
            let opened = request["opened"] as? Bool == true
            let root: AnyView
            switch spot {
            case .about: root = AnyView(AboutView(enrollment: browser.windows.enrollment))
            case .help: root = AnyView(IPhoneAskCard(enrollment: browser.windows.enrollment).padding(40).background(Palette.ground))
            case .newTab: root = AnyView(IPhoneAskLine(spot: .newTab, enrollment: browser.windows.enrollment, centred: true, opened: opened)
                .frame(width: Metrics.fieldWidth).padding(30).background(Palette.ground))
            }
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSApp.effectiveAppearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
                host.cacheDisplay(in: host.bounds, to: picture)
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path, "size": [Int(host.bounds.width), Int(host.bounds.height)]])
                } catch { answer(["error": error.localizedDescription]) }
                window.contentView = nil
            }
        default:
            answer(state())
        }
    }

    func news(in browser: Browser) {
        let answer = channel.send
        // The card after an update (see WhatsNew.swift), drawn off screen
        // to a PNG — the newest release's, whatever this build's version —
        // or every version's notes; "on" shows the card in the window, and
        // false puts it away.
        guard Store.testing else { answer(["error": "news only works on a --test run"]); return }
        guard let release = WhatsNew.releases.first else { answer(["error": "no release has a card"]); return }
        if let on = request["on"] as? Bool {
            browser.newsShowing = on
            answer(["showing": on])
            return
        }
        // "again": Search › What's New…, pressed through the menu as a
        // hand would (idea 968); back come the card's state and the item's.
        if request["again"] as? Bool == true {
            guard let app = NSApp.mainMenu?.items.first?.submenu,
                  let index = app.items.firstIndex(where: { $0.title == "What's New…" }) else {
                answer(["error": "no What's New… in the Search menu"]); return
            }
            browser.newsShowing = false
            app.update()
            let enabled = app.items[index].isEnabled
            app.performActionForItem(at: index)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                answer(["showing": browser.newsShowing, "enabled": enabled,
                        "menu": app.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)])
            }
            return
        }
        // "rows": the card's switches, in its order, as it would open now.
        if request["rows"] as? Bool == true {
            let rows = WhatsNew.rows(for: release, prefs: browser.prefs)
            answer(["version": release.version, "first": (rows.leading + rows.own).map(\.title), "earlier": rows.earlier.map(\.title)])
            return
        }
        guard let path = request["path"] as? String else { answer(["error": "news needs a path"]); return }
        let root: AnyView = request["about"] as? Bool == true
            ? AnyView(AboutView(enrollment: browser.windows.enrollment))
            : request["notes"] as? Bool == true
            ? AnyView(ReleaseNotesPanel(close: Button("Done", systemImage: "xmark") {}).padding(40).background(Palette.ground))
            : AnyView(WhatsNewCard(release: release, prefs: browser.prefs, enrollment: browser.windows.enrollment).padding(40).background(Palette.ground))
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSApp.effectiveAppearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
            host.cacheDisplay(in: host.bounds, to: picture)
            do {
                try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                answer(["saved": path, "size": [Int(host.bounds.width), Int(host.bounds.height)]])
            } catch { answer(["error": error.localizedDescription]) }
            window.contentView = nil
        }
    }

    func quit() {
        let answer = channel.send
        // ⌘Q, on a test run: the app ends the way it does for you, the
        // session and windows.json written on the way out.
        guard Store.testing else { answer(["error": "quit only works on a --test run"]); return }
        answer(["quitting": true])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }

    func alive(in browser: Browser, windows registry: Browsers) {
        let answer = channel.send
        // What is still in memory: tabs, their page views, and the web
        // processes those views run in, against what the rows hold. A
        // closed tab or window should leave nothing behind here
        // (Tests/memory_close.py). Read a turn later, once whatever the
        // close let go of has been released. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "alive only works on a --test run"]); return }
        DispatchQueue.main.async {
            let pages = browser.pageServices.views.allObjects
            let pids = Set(pages.compactMap { $0.value(forKey: "_webProcessIdentifier") as? Int }.filter { $0 > 0 })
            // The shared helpers too, where this WebKit names them.
            let ask: (NSObject?, String) -> Int = { object, name in
                guard let object, object.responds(to: NSSelectorFromString(name)) else { return 0 }
                return object.value(forKey: name) as? Int ?? 0
            }
            answer([
                "tabs": registry.pageServices.liveTabs.allObjects.count,
                "pages": pages.count,
                "processes": pids.sorted(),
                "inRows": registry.all.reduce(0) { $0 + $1.tabs.count + $1.parkedTabs.count },
                "built": registry.all.reduce(0) { $0 + ($1.tabs + $1.parkedTabs).filter { $0.built != nil }.count },
                "windows": registry.all.count,
                "urls": pages.map { $0.url?.absoluteString ?? "" },
                "gpu": pages.map { ask($0, "_gpuProcessIdentifier") }.first { $0 > 0 } ?? 0,
                "network": pages.map { ask($0.configuration.websiteDataStore, "_networkProcessIdentifier") }.first { $0 > 0 } ?? 0,
            ])
        }
    }

    func windows(in browser: Browser, windows registry: Browsers) {
        let answer = channel.send
        // The windows, oldest first, and what the tests do to them. Only
        // on a SEARCH_PROBE run: it opens and closes windows.
        guard Store.testing else { answer(["error": "windows only works on a --test run"]); return }
        let n = (request["n"] as? Int).map { $0 - 1 }
        switch request["action"] as? String {
        case "new": registry.newWindow()
        case "close":
            guard let n, registry.all.indices.contains(n) else { answer(["error": "no window \((n ?? -1) + 1)"]); return }
            registry.all[n].window?.close()
        case "reopen": _ = registry.reopenWindow()
        case "front":
            // The Nth window as if it had come to the front; a hidden
            // probe's windows never become key on their own.
            guard let n, registry.all.indices.contains(n) else { answer(["error": "no window \((n ?? -1) + 1)"]); return }
            registry.becameKey(registry.all[n])
        case "link":
            // A link from another app, the way macOS hands it over, and
            // "sender" the app's name, as its event says.
            guard let text = request["url"] as? String, let url = URL(string: text) else { answer(["error": "link needs a url"]); return }
            Links.arrived(url, sender: request["sender"] as? String, in: browser.windows)
        case "link-in":
            // One opened in the space chosen for it, as the chooser opens it.
            guard let text = request["url"] as? String, let url = URL(string: text),
                  let space = (request["space"] as? String).flatMap(UUID.init(uuidString:))
            else { answer(["error": "link-in needs a url and a space"]); return }
            answer(["opened": Links.open(url, in: space, little: request["little"] as? Bool == true, windows: browser.windows)])
            return
        case "frame":
            guard let n, registry.all.indices.contains(n), let f = request["frame"] as? [Double], f.count == 4 else { answer(["error": "frame needs N X Y W H"]); return }
            registry.all[n].window?.setFrame(NSRect(x: f[0], y: f[1], width: f[2], height: f[3]), display: false)
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            answer(["windows": registry.all.enumerated().map { index, b -> [String: Any] in
                [
                    "n": index + 1, "front": b === registry.front, "scene": b.inScene,
                    "shown": b.window?.isVisible ?? false, "files": b.usesFiles,
                    "away": registry.isAway(b.window),
                    "space": b.space.name, "tabs": b.tabs.map { $0.address?.absoluteString ?? "" },
                    "ids": b.tabs.map(Bench.short),
                    "profile": b.directory.profiles.profile(b.profileID).name,
                    "spaces": b.spaces.map(\.name),
                    "stores": b.tabs.map { $0.store.identifier?.uuidString ?? "default" },
                    "pins": b.tabs.filter { $0.pin != nil }.map { $0.pin ?? "" },
                    "frame": b.window.map { NSStringFromRect($0.frame) } ?? "",
                    // Profiles in one window (OneWindow.swift): tucked
                    // behind another profile's, and in the Window menu or not.
                    "tucked": b.tucked, "merge": b.mergeID?.uuidString ?? "",
                    "inWindowMenu": !(b.window?.isExcludedFromWindowsMenu ?? true),
                    "folded": b.folded, "open": b.isOpen, "shut": b.shut,
                ]
            }, "closedWindows": registry.lastClosedAt != nil, "keptAway": registry.keptAway,
               "littles": registry.littleWindows.all.map { $0.tab.address?.absoluteString ?? "" }])
        }
    }

    func settings(in browser: Browser) {
        let answer = channel.send
        // Settings as SettingsIndex has it (Tests/settings_layout.py):
        // every row with its section, group and keys; what Find a
        // setting finds for some words; a merged control moved as its
        // row moves it; the merged values read back. Test runs only.
        guard Store.testing else { answer(["error": "settings only works on a --test run"]); return }
        if let id = request["set"] as? String {
            guard let value = request["value"], SettingsIndex.apply(id, value, to: browser.prefs) else {
                answer(["error": "settings set ID VALUE: unknown id or value"]); return
            }
        }
        var reply: [String: Any] = ["values": SettingsIndex.values(browser.prefs),
                                    "settingsPage": browser.settingsPage.rawValue]
        if let words = request["find"] as? String {
            reply["found"] = SettingsIndex.find(words).map(SettingsIndex.describe)
        } else {
            reply["items"] = SettingsIndex.items.map(SettingsIndex.describe)
            reply["pages"] = SettingsPanel.Page.blocks.flatMap { $0 }.map(\.rawValue)
        }
        answer(reply)
    }

    func developerTools(in browser: Browser) {
        let answer = channel.send
        // Developer tools packages (DevToolsPackages) in a test run pointed
        // at a feed of its own: `install`/`remove` an id, `pick` one,
        // `open` a menu item of the picked one on the tab in front,
        // `close` its tools there, `load` an installed one (its checks
        // run again). Always what is offered, installed, loaded and why
        // one failed, and whether the release checks apply.
        guard Store.testing else { answer(["error": "devtools only works on a --test run"]); return }
        let packages = browser.pageServices.loading.packages
        let id = request["id"] as? String ?? ""
        switch request["action"] as? String {
        case "install": packages.install(id)
        case "remove": packages.remove(id)
        case "pick": packages.primaryID = id.isEmpty ? nil : id
        case "load": _ = packages.plugin(id)
        case "open": packages.open(request["item"] as? String ?? "", in: browser)
        case "close":
            if let web = browser.active?.built { packages.loaded.values.forEach { $0.close(webView: web) } }
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let web = browser.active?.built
            answer([
                "release": !DevToolsPackages.testing,
                "offered": packages.offered.map { ["id": $0.id, "version": $0.version, "url": $0.url.absoluteString] },
                "installed": packages.installed.keys.sorted(),
                "loaded": packages.loaded.keys.sorted(),
                "primary": packages.primary?.offer.id ?? "",
                "open": web.map { web in packages.loaded.filter { $0.value.isOpen(webView: web) }.keys.sorted() } ?? [],
                "states": packages.states.mapValues { String(describing: $0) },
                "folder": packages.folder.path,
            ])
        }
    }

    func update(in browser: Browser) {
        let answer = channel.send
        // The updater, for a test run pointed at its own feed: `check`
        // is the menu's Check for Updates…, `disk` the Download button.
        guard Store.testing else { answer(["error": "update only works on a --test run"]); return }
        let updater = browser.windows.updater
        switch request["action"] as? String {
        case "check": updater.checkByHand()
        case "disk": updater.openDisk()
        case "stage":
            // The notice's stage as told (UpdateNotice): "ready" or
            // "waiting" with a build, or "none".
            let build = request["build"] as? Int ?? Updater.build + 1
            let release = Updater.Release(version: "test \(build)", build: build,
                                          archive: URL(fileURLWithPath: "/dev/null"), dmg: URL(fileURLWithPath: "/dev/null"),
                                          sha256: nil, notes: nil, minimumSystemVersion: nil)
            switch request["to"] as? String {
            case "ready": updater.setStageForTest(.ready(release))
            case "waiting": updater.setStageForTest(.waiting(release))
            case "offered": updater.setStageForTest(.offered(release))
            case "fetching": updater.setStageForTest(.fetching(release))
            default: updater.setStageForTest(.none)
            }
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            answer(["stage": String(describing: updater.stage), "checking": updater.checking,
                    "disk": updater.diskVerdict, "fetchingDisk": updater.fetchingDisk])
        }
    }

    func appleScript(windows registry: Browsers) {
        let answer = channel.send
        // What a script reads of each browser window and small window,
        // and the current profile (Scripting.swift), read directly as
        // ScriptProfilesTests reads them: no Apple event is sent.
        guard Store.testing else { answer(["error": "applescript only works on a --test run"]); return }
        // "set": `set URL of tab N of window M` (each from 1, as a script
        // counts them; window as `windows` lists them, "little" for the
        // newest small window), through key-value coding as AppleScript's
        // set command does (#2668). "back": that tab's Back afterwards.
        // Answers what was refused, if anything, and the tab's history.
        if let text = request["set"] as? String ?? (request["back"] as? Bool == true ? "" : nil) {
            let m = (request["window"] as? Int ?? 1) - 1, n = (request["tab"] as? Int ?? 1) - 1
            let window = request["little"] as? Bool == true
                ? registry.littleWindows.all.last.flatMap { NSApp.window(withWindowNumber: $0.windowNumber) }
                : registry.all.indices.contains(m) ? registry.all[m].window : nil
            guard let window, case let tabs = window.scriptTabs, tabs.indices.contains(n)
            else { answer(["error": "applescript set: no such tab"]); return }
            let tab = Scripting.shown(in: window)[n]
            var refused: String?
            if request["back"] as? Bool == true {
                tab.back()
            } else {
                // Asked first, for the answer; the set itself goes the
                // script's way, and refuses again on its own.
                refused = Scripting.refusal(tab, in: window, to: text)
                tabs[n].setValue(text, forKey: "url")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (request["wait"] as? Double ?? 1.5)) {
                answer(["refused": refused ?? NSNull(), "url": tabs[n].url,
                        "back": tab.web.backForwardList.backList.map { $0.url.absoluteString },
                        "current": tab.web.backForwardList.currentItem?.url.absoluteString ?? NSNull()])
            }
            return
        }
        let read = { (window: NSWindow?) -> [String: Any] in
            ["tabs": window?.scriptTabs.map(\.url) ?? [], "current": window?.scriptCurrentTab?.url ?? NSNull(),
             "space": window?.scriptSpace ?? NSNull(), "profile": window?.scriptProfile ?? NSNull()]
        }
        answer(["windows": registry.all.map { read($0.window) },
                "littles": registry.littleWindows.all.map { read(NSApp.window(withWindowNumber: $0.windowNumber)) },
                "currentProfile": (NSApp.scriptCurrentProfile as? ScriptProfile)?.name ?? NSNull()])
    }
}
