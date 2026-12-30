import AppKit
import Combine
import WebKit

extension Bench.Invocation {
    func paceFrames(in browser: Browser) {
        let answer = channel.send
        guard Store.testing else { answer(["error": "paceframes is for test runs"]); return }
        let measurement = Task {
            do { channel.send(try await PaceFrames.measure(browser, request)) }
            catch { channel.send(["error": error.localizedDescription]) }
        }
        channel.keep(AnyCancellable { measurement.cancel() })
    }

    func foldFrames(in browser: Browser) {
        let answer = channel.send
        guard Store.testing else { answer(["error": "foldframes is for test runs"]); return }
        let measurement = Task {
            do { channel.send(try await FoldFrames.measure(browser, request)) }
            catch { channel.send(["error": error.localizedDescription]) }
        }
        channel.keep(AnyCancellable { measurement.cancel() })
    }

    func selectTold(in browser: Browser) {
        let answer = channel.send
        guard Store.testing else { answer(["error": "selecttold is for test runs"]); return }
        guard let window = browser.window else { answer(["error": "selecttold needs a window"]); return }
        let built = browser.tabs.filter { $0.built != nil }
        guard built.count >= 2 else { answer(["error": "selecttold needs two pages built"]); return }
        var told = 0
        let watch = browser.objectWillChange.sink { _ in told += 1 }
        browser.select(built[0])
        let afterFirst = told
        browser.select(built[1])
        let pair = told - afterFirst
        browser.select(built[0])
        let again = told - afterFirst - pair
        watch.cancel()
        window.contentView?.layoutSubtreeIfNeeded()
        answer(["tabs": browser.tabs.count, "firstPick": afterFirst, "secondPick": pair, "thirdPick": again])
    }

    func selectTime(in browser: Browser, using draws: ViewDraws) {
        let answer = channel.send
        // Two tabs picked in turn, the way a click picks one and then the
        // other: what the model does, then the window's layout and its
        // drawing, apart. The two have pages already built, so nothing
        // here is a page being made. Test runs only.
        guard Store.testing else { answer(["error": "selecttime is for test runs"]); return }
        guard let window = browser.window else { answer(["error": "selecttime needs a window"]); return }
        let awake = browser.tabs.filter { $0.built != nil }
        guard awake.count >= 2 else { answer(["error": "selecttime needs two pages built"]); return }
        let picks = min(400, request["picks"] as? Int ?? 20)
        let before = draws.bodies["row", default: 0]
        var times: [Double] = []
        var models: [Double] = []
        var layouts: [Double] = []
        for step in 0..<picks {
            let tab = awake[step % 2]
            let start = CFAbsoluteTimeGetCurrent()
            browser.select(tab)
            let modelled = CFAbsoluteTimeGetCurrent()
            window.contentView?.layoutSubtreeIfNeeded()
            let laid = CFAbsoluteTimeGetCurrent()
            window.displayIfNeeded()
            models.append((modelled - start) * 1000)
            layouts.append((laid - modelled) * 1000)
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        let sorted = times.sorted()
        let model = models.sorted()
        let laid = layouts.sorted()
        answer(["picks": times.count, "tabs": browser.tabs.count,
                "p50": (sorted[sorted.count / 2] * 10).rounded() / 10,
                "max": (sorted.last! * 10).rounded() / 10,
                "total": (times.reduce(0, +) * 10).rounded() / 10,
                "modelP50": (model[model.count / 2] * 10).rounded() / 10,
                "laidP50": (laid[laid.count / 2] * 10).rounded() / 10,
                "drawnP50": ((sorted[sorted.count / 2] - model[model.count / 2] - laid[laid.count / 2]) * 10).rounded() / 10,
                "rows": draws.bodies["row", default: 0] - before])
    }

    func moveTime(in browser: Browser, using draws: ViewDraws) {
        let answer = channel.send
        // A tab moved among the loose rows, over and over, the way a
        // carried row reorders as it passes another: what one move costs
        // the main thread, and how many rows are built for it. Test runs
        // only.
        guard Store.testing else { answer(["error": "movetime is for test runs"]); return }
        guard let window = browser.window, browser.tabs.count > 4 else {
            answer(["error": "movetime needs a window and tabs"]); return
        }
        let loose = browser.tabs.filter { $0.pin == nil }
        guard loose.count > 2 else { answer(["error": "movetime needs loose tabs"]); return }
        let tab = loose[1]
        // "via": "pin" moves it through the pins' own call (Browser.move),
        // "place": no model move at all, only the layout, "dirty": the
        // window told and nothing moved at all. "moves" sets how many,
        // "reduceMotion" whether the springs run.
        let via = request["via"] as? String
        let count = min(4000, request["moves"] as? Int ?? 20)
        if request.keys.contains("reduceMotion") { browser.prefs.motion.testReduceMotion = request["reduceMotion"] as? Bool }
        let before = draws.bodies["row", default: 0]
        var times: [Double] = []
        var models: [Double] = []
        for step in 0..<count {
            let to = step % 2 == 0 ? loose.count - 1 : 0
            let start = CFAbsoluteTimeGetCurrent()
            if via != "place" {
                if via == "dirty" {
                    browser.objectWillChange.send()
                } else if via == "pin" {
                    browser.move(tab, to: step % 2 == 0 ? browser.tabs.count - 1 : 0)
                } else {
                    browser.moveDisplayedTab(tab, to: to + browser.pinnedCount)
                }
            }
            let modelled = CFAbsoluteTimeGetCurrent()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            models.append((modelled - start) * 1000)
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        let sorted = times.sorted()
        let model = models.sorted()
        answer(["moves": times.count, "p50": (sorted[sorted.count / 2] * 10).rounded() / 10,
                "max": (sorted.last! * 10).rounded() / 10,
                "total": (times.reduce(0, +) * 10).rounded() / 10,
                "modelP50": (model[model.count / 2] * 10).rounded() / 10,
                "layoutP50": ((sorted[sorted.count / 2] - model[model.count / 2]) * 10).rounded() / 10,
                "rows": draws.bodies["row", default: 0] - before])
    }

    func bodies(using draws: ViewDraws) {
        let answer = channel.send
        // How many times each counted body was drawn (ViewDraws.count) since
        // the last ask, and cleared. Test runs only.
        guard Store.testing else { answer(["error": "bodies is for test runs"]); return }
        let counts = draws.bodies
        draws.bodies = [:]
        answer(["bodies": counts])
    }

    func observePerformance(in browser: Browser, windows registry: Browsers, using draws: ViewDraws) {
        let answer = channel.send
        // Tests/perf_many_tabs.py: the main run loop's passes for
        // `seconds`, summed up, with the app's CPU over them, what is
        // built and alive, and PerfLog's record from the launch on.
        // Test runs only.
        guard Store.testing else { answer(["error": "perfwatch is for test runs"]); return }
        let seconds = min(20, request["seconds"] as? Double ?? 3)
        let cpu0 = PerfLog.cpuMs()
        let samples = Bench.timePasses(draws: draws, for: seconds, from: CFAbsoluteTimeGetCurrent())
        channel.keep(samples.sink { passes in
            let pages = browser.pageServices.views.allObjects
            let pids = Set(pages.compactMap { $0.value(forKey: "_webProcessIdentifier") as? Int }.filter { $0 > 0 })
            let ask: (NSObject?, String) -> Int = { object, name in
                guard let object, object.responds(to: NSSelectorFromString(name)) else { return 0 }
                return object.value(forKey: name) as? Int ?? 0
            }
            var out = PerfLog.summary(passes)
            out["cpuMs"] = ((PerfLog.cpuMs() - cpu0) * 10).rounded() / 10
            out["seconds"] = seconds
            out["webPids"] = pids.sorted()
            out["gpu"] = pages.map { ask($0, "_gpuProcessIdentifier") }.first { $0 > 0 } ?? 0
            out["network"] = pages.map { ask($0.configuration.websiteDataStore, "_networkProcessIdentifier") }.first { $0 > 0 } ?? 0
            out["tabs"] = browser.tabs.count
            out["inRows"] = registry.all.reduce(0) { $0 + $1.tabs.count + $1.parkedTabs.count }
            out["built"] = registry.all.reduce(0) { $0 + ($1.tabs + $1.parkedTabs).filter { $0.built != nil }.count }
            out["asleep"] = registry.all.reduce(0) { $0 + ($1.tabs + $1.parkedTabs).filter { $0.asleep }.count }
            out["log"] = registry.performance.state()
            answer(out)
        })
    }

    func timeSpaceKey(in browser: Browser) {
        let answer = channel.send
        // A space switch from the keyboard, timed from the key press until
        // the space is taken (landedMs), its page is in the window
        // (pageMs) and the column has stopped working (settledMs: the end
        // of the last pass over 4 ms), within `seconds`. "index": ⌃N
        // (⌘N with "cmd") posted through the app's event queue as `press`
        // does, so the menus' key equivalents see it; "step": ±1, Next or
        // Previous Space as its command runs it (no key by default).
        // "glide": the slide a window on screen makes. Test runs only.
        guard Store.testing else { answer(["error": "perfkeyspace is for test runs"]); return }
        let seconds = min(10, request["seconds"] as? Double ?? 2)
        let from = browser.spaceID
        let start = CFAbsoluteTimeGetCurrent()
        var landed: Double?, page: Double?, ahead: Double?, settled = 0.0, longest = 0.0, busy = 0.0, woke: CFAbsoluteTime = 0
        let ms = { (t: CFAbsoluteTime) in ((t - start) * 10000).rounded() / 10 }
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { _, _ in
            woke = CFAbsoluteTimeGetCurrent()
        }
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
            let now = CFAbsoluteTimeGetCurrent()
            let began = woke > 0 ? woke : start
            let pass = (now - began) * 1000
            busy += pass
            longest = max(longest, pass)
            if pass > 4 { settled = ms(now) }
            woke = 0
            MainActor.assumeIsolated {
                if landed == nil, browser.spaceID != from { landed = ms(now) }
                // The new space's page on the stage ahead of its rows (a slide), or with them.
                if ahead == nil, browser.spaceMotion.pageAhead != nil || landed != nil { ahead = ms(now) }
                if landed != nil, page == nil, let web = browser.active?.built, web.window === browser.window,
                   !web.isHiddenOrHasHiddenAncestor {
                    page = ms(now)
                }
            }
        }
        let observers = [wake, sleep].compactMap { $0 }
        for o in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes) }
        browser.windows.swipes.glidesHidden = request["glide"] as? Bool ?? false
        if let step = request["step"] as? Int {
            browser.stepSpace(step)
        } else if let code = request["code"] as? Int, let chars = request["chars"] as? String {
            // Any key, as `press` posts it: Next / Previous Space on a
            // key of its own, the way a person runs it.
            var flags: NSEvent.ModifierFlags = []
            for name in request["mods"] as? [String] ?? [] {
                switch name {
                case "cmd": flags.insert(.command)
                case "shift": flags.insert(.shift)
                case "ctrl": flags.insert(.control)
                case "opt": flags.insert(.option)
                default: break
                }
            }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                                timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: browser.window?.windowNumber ?? 0, context: nil,
                                                characters: chars, charactersIgnoringModifiers: chars,
                                                isARepeat: false, keyCode: UInt16(code)) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        } else {
            let n = max(1, min(9, request["index"] as? Int ?? 2))
            let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
            let flags: NSEvent.ModifierFlags = request["cmd"] as? Bool == true ? .command : .control
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                                timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: browser.window?.windowNumber ?? 0, context: nil,
                                                characters: "\(n)", charactersIgnoringModifiers: "\(n)",
                                                isARepeat: false, keyCode: codes[n - 1]) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            browser.windows.swipes.glidesHidden = false
            for o in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
            answer(["landedMs": landed.map { $0 as Any } ?? NSNull(), "pageMs": page.map { $0 as Any } ?? NSNull(),
                    "aheadMs": ahead.map { $0 as Any } ?? NSNull(), "settledMs": settled, "longestMs": (longest * 10).rounded() / 10, "busyMs": (busy * 10).rounded() / 10,
                    "space": browser.space.name, "tabs": browser.tabs.count])
        }
    }

    func timeSelection(in browser: Browser, using draws: ViewDraws) {
        let answer = channel.send
        // The Nth tab of the row (loose or pinned, as the row has them)
        // picked, timed as perftimed times a command. Test runs only.
        guard Store.testing else { answer(["error": "perfselect is for test runs"]); return }
        let index = request["index"] as? Int ?? 0
        guard browser.tabs.indices.contains(index) else { answer(["error": "no tab \(index)", "tabs": browser.tabs.count]); return }
        let tab = browser.tabs[index]
        let wasBuilt = tab.built != nil
        let seconds = min(10, request["seconds"] as? Double ?? 0.8)
        let cpu0 = PerfLog.cpuMs()
        let start = CFAbsoluteTimeGetCurrent()
        let samples = Bench.timePasses(draws: draws, for: seconds, from: start)
        browser.select(tab)
        let call = ((CFAbsoluteTimeGetCurrent() - start) * 10000).rounded() / 10
        channel.keep(samples.sink { passes in
            var out = PerfLog.summary(passes)
            out["callMs"] = call
            out["cpuMs"] = ((PerfLog.cpuMs() - cpu0) * 10).rounded() / 10
            out["wasBuilt"] = wasBuilt
            out["pinned"] = tab.pin != nil
            answer(out)
        })
    }

    func timeSpace(in browser: Browser, using draws: ViewDraws) {
        let answer = channel.send
        // ⌃N to the Nth space, timed as foldtime times ⌘S: the switch
        // itself, then each pass of the main run loop for the next 1.8 s
        // (a slide lands a moment after its rows stop), with the rows
        // built in it. Test runs only.
        guard Store.testing else { answer(["error": "spacetime is for test runs"]); return }
        let index = (request["index"] as? Int ?? 1) - 1
        guard browser.spaces.indices.contains(index) else { answer(["error": "no space \(index + 1)"]); return }
        let pressed = CFAbsoluteTimeGetCurrent()
        let samples = Bench.timePasses(draws: draws, for: 1.8, from: pressed, watching: browser)
        // "glide": slid in as on screen, where a hidden window switches at once.
        browser.windows.swipes.glidesHidden = request["glide"] as? Bool ?? false
        browser.switchSpace(index: index)
        browser.windows.swipes.glidesHidden = false
        let call = ((CFAbsoluteTimeGetCurrent() - pressed) * 10000).rounded() / 10
        channel.keep(samples.sink { passes in
            answer(["space": browser.space.name, "tabs": browser.tabs.count, "callMs": call, "passes": passes])
        })
    }

    func timeSwipe(in browser: Browser, using draws: ViewDraws) {
        let answer = channel.send
        // Two fingers sideways over the column, as "space swipe" moves
        // them but a frame apart ("steps" moves "every" seconds apart),
        // then let go: each pass of the main run loop from the first
        // move until 1.5 s after the fingers let go (the space lands a
        // moment after its rows stop), with the rows built in it. Test
        // runs only.
        guard Store.testing else { answer(["error": "swipetime is for test runs"]); return }
        let dx = request["dx"] as? Double ?? -200
        let steps = max(1, request["steps"] as? Int ?? 12)
        let every = request["every"] as? Double ?? 1.0 / 60
        let from = browser.spaceID
        let start = CFAbsoluteTimeGetCurrent()
        let samples = Bench.timePasses(draws: draws, for: Double(steps) * every + 1.5, from: start, watching: browser)
        browser.windows.swipes.start(for: browser)
        browser.windows.swipes.began()
        func step(_ n: Int) {
            guard n < steps else {
                // Where the rows coming in were drawn, as the fingers let go.
                let previews = browser.spaceMotion.mapScrolled
                browser.windows.swipes.ended()
                channel.keep(samples.sink { passes in
                    answer(["landed": browser.spaceID != from, "space": browser.space.name,
                            "tabs": browser.tabs.count, "passes": passes,
                            "preview": previews[browser.spaceID].map(Double.init) as Any])
                })
                return
            }
            browser.windows.swipes.moved(along: dx / Double(steps))
            DispatchQueue.main.asyncAfter(deadline: .now() + every) { step(n + 1) }
        }
        step(0)
    }

    func spaceNotch(in browser: Browser) {
        let answer = channel.send
        // One notch of a mouse wheel over the tabs (DX sideways in the
        // column, DY in the bar across the top), a line at a time, as a
        // wheel sends it, read by the swipe as the real one is. Back:
        // whether it was taken, and the space and the card after.
        guard Store.testing else { answer(["error": "spacenotch is for test runs"]); return }
        guard let window = browser.window else { answer(["error": "no window"]); return }
        let dx = Int32(request["dx"] as? Int ?? -1), dy = Int32(request["dy"] as? Int ?? 0)
        browser.windows.swipes.start(for: browser)
        let inWindow = browser.prefs.sidebar
            ? NSPoint(x: min(60, browser.prefs.columnWidth / 2), y: window.frame.height / 2)
            : NSPoint(x: window.frame.width / 2, y: window.frame.height - browser.prefs.stripHeight / 2)
        // COUNT notches EVERY seconds apart, as a wheel turned on sends
        // them; with POINTS, each a step of that many points with no
        // phase, as a wheel smoothed by its driver (Logi Options+) does.
        let count = max(1, request["count"] as? Int ?? 1)
        let every = request["every"] as? Double ?? 0.1
        let points = request["points"] as? Double
        // PEN: a tablet pen's pan instead (PenPan), the pen near the
        // tablet for the run; INVERTED: macOS's natural scrolling on for
        // it, as the event says (isDirectionInvertedFromDevice).
        let pen = request["pen"] as? Bool ?? false
        let inverted = request["inverted"] as? Bool ?? false
        func notch() -> NSEvent? {
            guard let points else {
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return nil }
                if inverted { cg.setIntegerValueField(CGEventField(rawValue: 137)!, value: 1) }
                return NSEvent(cgEvent: cg)
            }
            let x = Double(dx.signum()) * points, y = Double(dy.signum()) * points
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0) else { return nil }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(y))
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(x))
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: x)
            if inverted { cg.setIntegerValueField(CGEventField(rawValue: 137)!, value: 1) }
            return NSEvent(cgEvent: cg)
        }
        guard let first = notch() else { answer(["error": "no wheel event"]); return }
        var taken = 0
        for n in 0..<count {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(n) * every) {
                if let event = n == 0 ? first : notch(), browser.windows.swipes.feed(event, in: window, at: inWindow, pen: pen) { taken += 1 }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(count - 1) * every + 0.8) {
            answer(["taken": count == 1 ? (taken == 1) as Any : taken as Any, "precise": first.hasPreciseScrollingDeltas,
                    "space": browser.space.name, "index": browser.spaces.firstIndex { $0.id == browser.spaceID } ?? -1,
                    "making": browser.makingSpace])
        }
    }

    func spaceStroke(in browser: Browser, windows registry: Browsers) {
        let answer = channel.send
        // One stroke of two fingers over the tabs (DX sideways, DY up or
        // down for the bar across the top), as the
        // trackpad sends it: may-begin, began, DX points in STEPS moves
        // over MS milliseconds, ended, and GLIDE momentum events after,
        // each read by the swipe as the real ones are (SpaceSwipe.feed).
        // Back: the rows' place and the space every 1/120 s until 2 s
        // after, how many slides set off, and which events were taken.
        // Test runs only.
        guard Store.testing else { answer(["error": "spacestroke is for test runs"]); return }
        guard let window = browser.window else { answer(["error": "no window"]); return }
        let dx = request["dx"] as? Double ?? -120
        let dy = request["dy"] as? Double ?? 0
        let steps = max(2, request["steps"] as? Int ?? 10)
        let ms = max(1, request["ms"] as? Double ?? 150)
        let glide = request["glide"] as? Int ?? 40
        let every = request["glideEvery"] as? Double ?? 1.0 / 60
        // A swipe between pages told this long after the glide's last
        // event, as the trackpad's settings can send one for the stroke.
        let swipeAfter = request["swipeAfter"] as? Double
        browser.windows.swipes.start(for: browser)
        // Over the column, halfway down; or over the bar across the top;
        // or, "overField", over the middle of the field being typed in.
        var inWindow = browser.prefs.sidebar
            ? NSPoint(x: min(60, browser.prefs.columnWidth / 2), y: window.frame.height / 2)
            : NSPoint(x: window.frame.width / 2, y: window.frame.height - browser.prefs.stripHeight / 2)
        if request["overField"] as? Bool == true {
            guard let editor = window.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField
            else { answer(["error": "no field is being typed in"]); return }
            let box = field.convert(field.bounds, to: nil)
            inWindow = NSPoint(x: box.midX, y: box.midY)
        }
        var taken: [String] = []
        func send(_ phase: Int64, _ momentum: Int64, _ x: Double, _ y: Double = 0) {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y)
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(y))
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: x)
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(x))
            guard let event = NSEvent(cgEvent: cg) else { return }
            let kept = browser.windows.swipes.feed(event, in: window, at: inWindow)
            taken.append("\(phase)/\(momentum):\(kept ? "taken" : "let")")
        }
        let starts = browser.windows.swipes.slides.started
        let index = { (id: UUID?) -> Int in id.flatMap { id in browser.spaces.firstIndex { $0.id == id } } ?? -1 }
        var samples: [[Double]] = []
        let began = CACurrentMediaTime()
        let total = ms / 1000 + Double(glide) * every + 2
        // The look a window's wash draws most of: its colour's number,
        // 0 for none, 99 for a gradient.
        let drawn = { (b: Browser) -> Double in
            let look = b.spaceMotion.washMix.now.map { $0.amount >= 0.5 ? $0.toward : $0.from } ?? b.chromeWash
            switch look {
            case .colour(let n)?: return Double(n)
            case .gradient?: return 99
            case nil: return 0
            }
        }
        // How much of the Home background lies behind a window's chrome.
        let home = { (b: Browser) -> Double in b.spaceMotion.washMix.now?.homeShare ?? (b.homeBehindChrome ? 1 : 0) }
        let sampler = Timer.publish(every: 1.0 / 120, on: .main, in: .common).autoconnect().sink { _ in
            // Then the colour drawn: the space the wash is of, and
            // while a swipe mixes two (WashMix) the space each look
            // is first worn by and how far from the one to the other
            // (-1 for no mix).
            let worn = { (look: SpaceLook?) -> Double in Double(browser.spaces.firstIndex { $0.look == look } ?? -1) }
            let mix = browser.spaceMotion.washMix.now
            samples.append([CACurrentMediaTime() - began, Double(browser.spaceSwipe),
                            Double(index(browser.spaceID)), Double(index(browser.spaceMotion.coming)),
                            Double(index(browser.washSpace.id)), mix.map { worn($0.from) } ?? -1,
                            mix.map { worn($0.toward) } ?? -1, mix.map { Double($0.amount) } ?? -1,
                            drawn(browser), registry.front === browser ? 1 : 0, registry.front.map(drawn) ?? -1,
                            home(browser), registry.front.map(home) ?? -1])
        }
        send(128, 0, 0)
        send(1, 0, 0)
        let each = ms / 1000 / Double(steps)
        for n in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + each * Double(n)) {
                send(2, 0, dx / Double(steps), dy / Double(steps))
                if n == steps { send(4, 0, 0) }
            }
        }
        for n in 0..<glide {
            DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000 + every * Double(n + 1)) {
                let k = pow(0.9, Double(n + 1))
                send(0, n == 0 ? 1 : (n == glide - 1 ? 3 : 2), dx / Double(steps) * k, dy / Double(steps) * k)
            }
        }
        // A second stroke, "then" points along, begun "thenAfter"
        // seconds after the first let go: the hand going on before the
        // rows it sent have arrived.
        if let then = request["then"] as? Double {
            let after = ms / 1000 + (request["thenAfter"] as? Double ?? 0.05)
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                send(128, 0, 0)
                send(1, 0, 0)
            }
            for n in 1...10 {
                DispatchQueue.main.asyncAfter(deadline: .now() + after + Double(n) / 60) {
                    send(2, 0, then / 10)
                    if n == 10 { send(4, 0, 0) }
                }
            }
        }
        if let swipeAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000 + every * Double(glide) + swipeAfter) {
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0),
                      let carrier = NSEvent(cgEvent: cg) else { return }
                let kept = browser.windows.swipes.feedSwipe(dx < 0 || dy < 0 ? -1 : 1, carrier: carrier, in: window, at: inWindow)
                taken.append("swipe:\(kept ? "taken" : "let")")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + total + (swipeAfter ?? 0)) {
            sampler.cancel()
            answer(["slides": browser.windows.swipes.slides.started - starts, "samples": samples, "events": taken, "making": browser.makingSpace,
                    "space": index(browser.spaceID), "width": Double(SpaceSwipe.page(browser))])
        }
    }

    func edgeTime(in browser: Browser, using draws: ViewDraws) {
        let answer = channel.send
        // The column's edge taken from one width to another a frame at a
        // time ("steps" of "every" seconds), as a hand drags it: each
        // pass of the main run loop until 0.8 s after. Test runs only.
        guard Store.testing else { answer(["error": "edgetime is for test runs"]); return }
        let from = request["from"] as? Double ?? 340
        let to = request["to"] as? Double ?? 220
        let steps = max(1, request["steps"] as? Int ?? 60)
        let every = request["every"] as? Double ?? 1.0 / 60
        let held = request["held"] as? Bool ?? true
        browser.prefs.sideWidth = CGFloat(from)
        let start = CFAbsoluteTimeGetCurrent()
        let samples = Bench.timePasses(draws: draws, for: Double(steps) * every + 0.8, from: start, watching: browser)
        // Where the page in front is drawn at each step, and its window's
        // width: the page's ends against the column's edge and the far one.
        var drawn: [[String: Double]] = []
        func look(_ width: CGFloat?) {
            guard let web = browser.active?.web, let window = web.window else { return }
            let frame = web.convert(web.bounds, to: nil)
            drawn.append(["edge": Double(width ?? browser.prefs.columnWidth), "minX": Double(frame.minX),
                          "maxX": Double(frame.maxX), "window": Double(window.frame.width)])
        }
        func step(_ n: Int) {
            guard n <= steps else {
                if held {
                    browser.columnProbe?.edgeWidths.send(nil)
                    browser.prefs.sideWidth = CGFloat(to)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { look(nil) }
                channel.keep(samples.sink { passes in answer(["passes": passes, "drawn": drawn]) })
                return
            }
            if n > 1 { look(CGFloat(from + (to - from) * Double(n - 1) / Double(steps))) }
            let width = CGFloat(from + (to - from) * Double(n) / Double(steps))
            if held { browser.columnProbe?.edgeWidths.send(width) }
            else { browser.prefs.sideWidth = width }
            DispatchQueue.main.asyncAfter(deadline: .now() + every) { step(n + 1) }
        }
        step(1)
    }

    func bookmarkSweep(in browser: Browser, using draws: ViewDraws) {
        let answer = channel.send
        // Bookmarks kept and then let go, one a frame, as the star or a
        // folder's menu would: how many rows of the column and how many
        // bookmarks bars were built again along the way, and how long
        // each pass of the main run loop carrying an edit took. Test
        // runs only: it writes the world's bookmarks.
        guard Store.testing else { answer(["error": "bookmarksweep is for test runs"]); return }
        let count = request["count"] as? Int ?? 10
        let interval = request["interval"] as? Double ?? 1.0 / 60
        let urls = (0..<count).compactMap { URL(string: "https://bookmarksweep.test/\($0)") }
        var made: [Bookmark.ID] = []
        let clock = LoopClock()
        draws.bodies = [:]
        clock.start()
        func edit(_ n: Int) {
            guard n < urls.count * 2 else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    clock.stop()
                    answer([
                        "edits": urls.count * 2, "tabs": browser.tabs.count,
                        "bodies": draws.bodies, "left": browser.bookmarks.count,
                        "editMs": LoopClock.summary(clock.marked),
                        "otherMs": LoopClock.summary(clock.unmarked),
                    ])
                }
                return
            }
            clock.mark()
            if n < urls.count {
                if let kept = browser.bookmarks.add(urls[n], title: "Sweep \(n)") { made.append(kept.id) }
            } else {
                if n - urls.count < made.count { browser.bookmarks.remove(made[n - urls.count]) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + interval) { edit(n + 1) }
        }
        edit(0)
    }
}
