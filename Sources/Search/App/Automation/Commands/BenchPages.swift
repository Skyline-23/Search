import AppKit
import Combine
import WebKit

extension Bench.Invocation {
    func pointerLock(in browser: Browser) {
        let answer = channel.send
        // WebKit's question whether a page may have the pointer, asked as
        // WebKit asks it (PointerLock): a hidden probe's page is never
        // focused, so WebKit refuses it before Search is asked at all.
        // The page's own click, and so the gesture, are real (tap).
        guard Store.testing else { answer(["error": "pointerlock is for test runs"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        browser.askedForPointerLock(tab.web) { given in
            answer(["given": given, "answered": browser.pageServices.input.pointer.answered])
        }
    }

    func copyAddress(in browser: Browser) {
        let answer = channel.send
        // Copy Address (⇧⌘C) on the tab in front, onto a pasteboard of
        // the bench's own, never the Mac's; what it holds then.
        let board = NSPasteboard(name: NSPasteboard.Name("search.bench.address"))
        board.clearContents()
        browser.copyAddress(to: board)
        answer(["copied": board.string(forType: .string) ?? ""])
    }

    func cookies(in browser: Browser) {
        let answer = channel.send
        // A test run's own store: each cookie's name, where it goes and
        // how it was set — never its value, only how long it is.
        guard Store.testing else { answer(["error": "cookies is for test runs"]); return }
        let store = browser.tabs.first?.web.configuration.websiteDataStore ?? browser.directory.websites.profile(Profile.personalID)
        Task { @MainActor in
            let all = await store.httpCookieStore.allCookies()
            answer(["cookies": all.map { c -> [String: Any] in
                ["name": c.name, "domain": c.domain, "path": c.path, "secure": c.isSecure,
                 "httpOnly": c.isHTTPOnly, "session": c.isSessionOnly, "sameSite": c.sameSitePolicy?.rawValue ?? "",
                 "expires": c.expiresDate?.timeIntervalSince1970 ?? 0, "length": c.value.count]
            }])
        }
    }

    func closeTab(in browser: Browser) {
        let answer = channel.send
        if (request["id"] as? String) == "all" {
            let mine = browser.tabs.filter { $0.bench && !$0.agent }
            mine.forEach { browser.close($0) }
            answer(["closed": mine.count])
            return
        }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        guard tab.bench else {
            answer(["error": "not a bench tab — only tabs the bench opened can be closed from here"])
            return
        }
        browser.close(tab)
        answer(["closed": 1])
    }

    func setMuted(in browser: Browser) {
        let answer = channel.send
        // The tab's speaker turned off, as its button would: for probes,
        // whose media must never be heard. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "mute only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        if !tab.muted { tab.toggleMute() }
        answer(["muted": tab.muted])
    }

    func sleepTab(in browser: Browser) {
        let answer = channel.send
        // Now rather than after half an hour, but past every other check
        // a tab has to clear — the answer says which one kept it awake.
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        // With "hand", as Put to Sleep asks: a pin on screen's space too (#1900).
        channel.keep(browser.sleep(tab, byHand: request["hand"] as? Bool == true).sink { said in
            answer(["said": said, "asleep": tab.asleep])
        })
    }

    func reloadPage(in browser: Browser) {
        let answer = channel.send
        // Every tab the bench opened, reloaded at once, as a run of ⌘R
        // over many tabs would. Test runs only.
        guard Store.testing else { answer(["error": "reload is for test runs"]); return }
        let mine = browser.tabs.filter(\.bench)
        mine.forEach { $0.reload() }
        answer(["reloaded": mine.count])
    }

    func loadTurns(in browser: Browser) {
        let answer = channel.send
        // Pages out of sight loading in their turn, and waiting for one
        // (LoadTurns), beside the tabs whose pages say they are loading.
        answer(["at": browser.pageServices.turns.at, "inTurn": browser.pageServices.turns.loadingCount, "waiting": browser.pageServices.turns.waitingCount,
                "loading": browser.tabs.filter(\.loading).count,
                "webLoading": browser.tabs.filter { $0.built?.isLoading == true }.count])
    }

    func loadingPasses(in browser: Browser, using draws: ViewDraws) {
        let answer = channel.send
        // Each pass of the main run loop for "seconds", with the column's
        // rows, the column and the window drawn again in it, and how many
        // times the window (Browser) and its tabs said they changed: what
        // pages loading in the tabs cost the window. "swipe": DX points
        // over the column, a frame apart, "after" seconds in. Test runs only.
        guard Store.testing else { answer(["error": "passes is for test runs"]); return }
        let seconds = request["seconds"] as? Double ?? 3
        let start = CFAbsoluteTimeGetCurrent()
        var told: [Double] = []
        var tabsTold = 0
        var watching: [AnyCancellable] = [browser.objectWillChange.sink { _ in
            told.append(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded())
        }]
        for tab in browser.tabs { watching.append(tab.objectWillChange.sink { _ in tabsTold += 1 }) }
        draws.bodies = [:]
        var drawn: [String: Int] = [:]
        var woke: CFAbsoluteTime = 0
        // The main thread's own time on a processor in each pass: far
        // under the pass's length, it was ready but kept waiting.
        var wokeCPU: UInt64 = 0
        var passes: [[String: Any]] = []
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { _, _ in
            woke = CFAbsoluteTimeGetCurrent()
            wokeCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        }
        let rest = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
            let now = CFAbsoluteTimeGetCurrent()
            let began = woke > 0 ? woke : start
            let cpu = wokeCPU > 0 ? Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - wokeCPU) / 1e6 : 0
            wokeCPU = 0
            var pass: [String: Any] = ["at": ((began - start) * 1000).rounded(), "ms": ((now - began) * 10000).rounded() / 10,
                                       "cpu": (cpu * 10).rounded() / 10]
            for (name, n) in draws.bodies where n != drawn[name, default: 0] {
                pass[name] = n - drawn[name, default: 0]
            }
            drawn = draws.bodies
            passes.append(pass)
            woke = 0
        }
        let observers = [wake, rest].compactMap { $0 }
        for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        if let dx = request["swipe"] as? Double {
            func step(_ n: Int) {
                if n == 0 {
                    browser.windows.swipes.start(for: browser)
                    browser.windows.swipes.began()
                }
                guard n < 12 else { browser.windows.swipes.ended(); return }
                browser.windows.swipes.moved(along: dx / 12)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 120) { step(n + 1) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (request["after"] as? Double ?? 0.5)) { step(0) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            for observer in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            watching.removeAll()
            answer(["passes": passes, "browserTold": told, "tabsTold": tabsTold,
                    "loading": browser.tabs.filter(\.loading).count, "turns": browser.pageServices.turns.at])
        }
    }

    func failDNS(in browser: Browser) {
        let answer = channel.send
        // Test run: the next TIMES loads of HOST fail as if its name
        // couldn't be looked up, or with "code" (DNSRetry); "network": true, as if the
        // Mac's network had just changed. What is left to fail.
        let retries = browser.pageServices.retries
        guard Store.testing, let probe = retries.probe else {
            answer(["error": "dnsfail only works on a --test run"])
            return
        }
        if let host = (request["host"] as? String)?.lowercased() {
            probe.fail(host, times: request["times"] as? Int ?? 1,
                       code: request["code"] as? Int ?? NSURLErrorCannotFindHost)
        }
        if request["network"] as? Bool == true { retries.networkChanged() }
        answer(["left": probe.remaining])
    }

    func nowPlaying(in browser: Browser) {
        let answer = channel.send
        // Whether this app is the Mac's Now Playing app, the one the media
        // keys and AirPods taps go to, as WebKit has it for the tab's
        // page (#512). WebKit's own tests ask the same way; a test run
        // only, since it is WebKit's private side.
        guard Store.testing else { answer(["error": "nowplaying only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        let ask = NSSelectorFromString("_requestActiveNowPlayingSessionInfo:")
        guard tab.web.responds(to: ask), let imp = tab.web.method(for: ask) else {
            answer(["error": "this WebKit has no Now Playing info"]); return
        }
        typealias Reply = @convention(block) (ObjCBool, ObjCBool, NSString?, Double, Double, Int) -> Void
        typealias Ask = @convention(c) (AnyObject, Selector, Reply) -> Void
        let reply: Reply = { active, registered, title, _, _, _ in
            MainActor.assumeIsolated {
                answer(["active": active.boolValue, "registered": registered.boolValue, "title": (title as String?) ?? "",
                        "hushing": tab.hushing, "pacing": tab.pacing])
            }
        }
        unsafeBitCast(imp, to: Ask.self)(tab.web, ask, reply)
    }

    func imageData(in browser: Browser) {
        let answer = channel.send
        // What Copy Image fetches, timed, without touching the pasteboard:
        // a test run must never take the person's clipboard.
        guard let tab = Bench.find(request, in: browser),
              let url = (request["url"] as? String).flatMap(URL.init(string:))
        else { answer(["error": "imageData needs id and url"]); return }
        let started = CACurrentMediaTime()
        Task { @MainActor in
            let data = await browser.imageData(at: url, in: tab)
            answer([
                "bytes": data?.count ?? -1,
                "ms": Int((CACurrentMediaTime() - started) * 1000),
                "reasonable": await Browser.reasonable(data),
            ])
        }
    }

    func developerMode(in browser: Browser) {
        let answer = channel.send
        // Developer Mode (DevMode.swift) for a tab's site, as its site
        // card's switch and ⇧⌥⌘I set it: "set" true/false, "cache"
        // true/false for its cache off, "reload" true reloads as ⌘R
        // does. Test runs only.
        guard Store.testing else { answer(["error": "devmode only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        let mode = tab.services.loading.dev
        if let on = request["set"] as? Bool { mode.set(on, for: tab.pageAddress, shy: tab.shy) }
        if request["toggle"] as? Bool == true {
            browser.select(tab)
            browser.toggleDeveloperMode()
        }
        if let off = request["cache"] as? Bool { mode.setSkipsCache(off, for: tab.pageAddress) }
        if let on = request["reach"] as? Bool { mode.setReachesLocal(on, for: tab) }
        if request["reload"] as? Bool == true { tab.reload() }
        answer(["on": mode.isOn(tab), "local": mode.local, "reach": mode.reachesLocal(tab.pageAddress, shy: tab.shy), "cacheOff": mode.skipsCache(tab.pageAddress),
                "sites": mode.sites, "address": tab.pageAddress?.absoluteString ?? "",
                "command": Command.named("view.developerMode") != nil])
    }

    func keptFiles(in browser: Browser) {
        let answer = channel.send
        // A sleeping tab's picture, as kept for its waking, written to a
        // file: its size in pixels, what NSImage makes of it, and the
        // page's own size. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "kept only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        var out: [String: Any] = ["asleep": tab.asleep, "page": tab.built.map { NSStringFromSize($0.bounds.size) } ?? "none"]
        if let data = tab.keptPicture {
            if let path = request["path"] as? String { try? data.write(to: URL(fileURLWithPath: path)) }
            if let rep = NSBitmapImageRep(data: data) { out["pixels"] = "\(rep.pixelsWide)x\(rep.pixelsHigh)" }
            if let image = NSImage(data: data) { out["image"] = NSStringFromSize(image.size) }
        }
        if let cover = tab.cover { out["cover"] = NSStringFromSize(cover.size) }
        answer(out)
    }

    func player(in browser: Browser) {
        let answer = channel.send
        // What plays in another tab, at the foot of the sidebar
        // (Player.swift): the tab it is for, and whether it was paused
        // from there. With "act", what its buttons do first — still,
        // play or away — or "go", a click on it, which takes the window
        // over: a test run only, as select is.
        if let act = request["act"] as? String {
            guard Store.testing else { answer(["error": "player's act only works on a --test run"]); return }
            guard let tab = browser.player else { answer(["error": "nothing plays out of sight"]); return }
            switch act {
            case "still": tab.still()
            case "play": tab.playAgain()
            case "away": tab.handPause()
            case "go": browser.goToPlayer(tab)
            default: answer(["error": "act is still, play, away or go"]); return
            }
        }
        let tab = browser.player
        answer(["tab": tab.map { Bench.short($0) } ?? "", "tabs": browser.players.map { Bench.short($0) },
                "stilled": tab?.stilled ?? false,
                "noisy": tab?.noisy ?? false, "sounding": browser.sounding.count])
    }
}
