import AppKit
import Combine
import SwiftUI
import WebKit

extension Bench.Invocation {
    func wheelNotches(in browser: Browser) {
        let answer = channel.send
        // A mouse wheel's notches on a tab's page, as a wheel that steps
        // in lines sends them, and where the page was every 4 ms from
        // the first: the positions it went through say whether a notch
        // jumped or glided (WheelGlide). "smooth" sets the switch first.
        // Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "notches only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser), let web = tab.built else { answer(Bench.missing(request)); return }
        if let on = request["smooth"] as? Bool { browser.prefs.wheelGlides = on }
        let notches = request["notches"] as? Int ?? 3
        let gap = (request["gap"] as? Double ?? 250) / 1000
        let lines = request["lines"] as? Double ?? -1
        let probe = request["probe"] as? String ?? "scrollY"
        // The page's middle, in the window. A hidden probe's window is on
        // no screen, so the notch carries the place as the window's own
        // point, which is how WebKit reads an event from no window.
        let middle = web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), to: nil)
        func notch() -> NSEvent? {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)
            else { return nil }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: lines)
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(lines.rounded()))
            let height = NSScreen.screens.first?.frame.height ?? 0
            cg.location = CGPoint(x: middle.x, y: height - middle.y)
            return NSEvent(cgEvent: cg)
        }
        let start = CACurrentMediaTime()
        var seen: [[Int]] = []
        let look = Timer.publish(every: 0.004, on: .main, in: .common).autoconnect().sink { _ in
            let t = Int((CACurrentMediaTime() - start) * 1000)
            web.evaluateJavaScript(probe) { value, _ in
                let y = (value as? NSNumber)?.intValue ?? -1
                if seen.last?[1] != y { seen.append([t, y]) }
            }
        }
        for n in 0..<notches {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 + Double(n) * gap) {
                if let e = notch() { web.scrollWheel(with: e) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 + Double(notches) * gap + 0.6) {
            look.cancel()
            // Steps of a notch: positions it went through before the next.
            answer(["positions": seen, "last": seen.last?[1] ?? -1, "smooth": browser.prefs.wheelGlides])
        }
    }

    func peek(in browser: Browser) {
        let answer = channel.send
        // A link's page in the peek panel over the tab in front, as a
        // shift-click on it would open it (see Peek.swift); "close" puts
        // it away. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "peek only works on a --test run"]); return }
        if request["url"] as? String == "close" {
            browser.closePeek()
            answer(["peek": ""])
            return
        }
        // "pinch": two fingers spreading on the peek, a list of steps
        // ending as the fingers lift (see PageView.peekPinch).
        if let steps = request["pinch"] as? [Double] {
            guard let page = browser.peekTab?.built as? PageView else { answer(["error": "no peek"]); return }
            page.peekPinch(.began, by: 0)
            for step in steps { page.peekPinch(.changed, by: CGFloat(step)) }
            let pinch = browser.peekPinch
            page.peekPinch(request["cancel"] as? Bool == true ? .cancelled : .ended, by: 0)
            answer(["pinch": Double(pinch), "peek": browser.peekTab?.address?.absoluteString ?? ""])
            return
        }
        // "dusk": whether the peek's page is darkened, and how its site
        // was seen (Darken pages, #2368).
        if request["dusk"] as? Bool == true {
            guard let peek = browser.peekTab else { answer(["error": "no peek"]); return }
            answer(["dusked": peek.dusked, "duskNative": peek.duskNative.map { $0 ? "dark" : "light" } ?? "",
                    "peek": peek.address?.absoluteString ?? ""])
            return
        }
        // "focus": the peek's page has the keys, as a click on it leaves
        // them (PageView.takeFocusAsIfClicked).
        if request["focus"] as? Bool == true {
            guard let page = browser.peekTab?.built else { answer(["error": "no peek"]); return }
            page.takeFocusAsIfClicked()
            answer(["keys": page.window?.firstResponder === page])
            return
        }
        // "js": run in the peek's page, in front or hidden.
        if let js = request["js"] as? String {
            guard let page = browser.peekTab?.built else { answer(["error": "no peek"]); return }
            page.evaluateJavaScript(js) { value, error in
                if let error { answer(["error": error.localizedDescription]); return }
                answer(["value": Bench.plain(value)])
            }
            return
        }
        guard let tab = browser.active, let text = request["url"] as? String, let url = URL(string: text)
        else { answer(["error": "peek needs a tab in front and an address"]); return }
        browser.peek(url, from: tab)
        answer(["peek": url.absoluteString])
    }

    func pull(in browser: Browser) {
        let answer = channel.send
        // Two fingers sideways over the page: DX points in STEPS scroll
        // events spread over MS milliseconds, with a trackpad's phases,
        // handed to the page's view — for the swipe back and forward.
        // Reports where the tab is after. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "pull only works on a --test run"]); return }
        guard let tab = browser.active, let web = tab.built, let dx = request["dx"] as? Double
        else { answer(["error": "pull needs a loaded tab and a distance"]); return }
        let steps = max(2, request["steps"] as? Int ?? 10)
        let ms = max(1, request["ms"] as? Double ?? 200)
        let before = tab.address?.absoluteString ?? ""
        // Over the middle of the page. An event made here has no window,
        // so AppKit hands WebKit its screen point as the point in the
        // window: left where it starts, the pointer's, the page saw the
        // scroll only while the pointer happened to be over it. Put where
        // the page's middle is in its window, measured the way AppKit
        // measures a screen point (from the top of the main screen).
        let middle = web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), to: nil)
        let over = CGPoint(x: middle.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - middle.y)
        // "dy": up or down along with it, spread the same way. "back":
        // drawn back this far after DX, in steps of its own, before the
        // fingers lift. "down": a flick down of that many points, let go
        // with its glide still going when the sideways one starts (#1389).
        let dy = request["dy"] as? Double ?? 0
        let back = request["back"] as? Double ?? 0
        let down = request["down"] as? Double ?? 0
        func send(_ phase: Int64, _ delta: Double, _ vertical: Double = 0, momentum: Int64 = 0) {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(vertical), wheel2: Int32(delta), wheel3: 0) else { return }
            cg.location = over
            cg.setIntegerValueField(CGEventField(rawValue: 88)!, value: 1) // kCGScrollWheelEventIsContinuous
            cg.setIntegerValueField(CGEventField(rawValue: 99)!, value: phase) // kCGScrollWheelEventScrollPhase
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            cg.setIntegerValueField(CGEventField(rawValue: 97)!, value: Int64(delta)) // kCGScrollWheelEventPointDeltaAxis2
            cg.setIntegerValueField(CGEventField(rawValue: 96)!, value: Int64(vertical)) // kCGScrollWheelEventPointDeltaAxis1
            if let event = NSEvent(cgEvent: cg) { web.scrollWheel(with: event) }
        }
        var start = 0.0
        if down != 0 {
            send(1, 0)
            for _ in 1...4 { send(2, 0, -down / 4) }
            send(4, 0)
            // The glide: on through the sideways gesture's start.
            for n in 0..<12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016 * Double(n + 1)) {
                    send(0, 0, -down / 8 * pow(0.85, Double(n + 1)), momentum: n == 0 ? 1 : (n == 11 ? 3 : 2))
                }
            }
            start = 0.06
        }
        let backSteps = back > 0 ? max(2, steps / 2) : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + start) { send(1, 0) }
        for n in 1...(steps + backSteps) {
            DispatchQueue.main.asyncAfter(deadline: .now() + start + ms / 1000 * Double(n) / Double(steps)) {
                if n <= steps {
                    send(2, dx / Double(steps), dy / Double(steps))
                } else {
                    send(2, -(dx < 0 ? -1 : 1) * back / Double(backSteps))
                }
                if n == steps + backSteps { send(4, 0) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + start + ms / 1000 * Double(steps + backSteps) / Double(steps) + 1.2) {
            answer(["before": before, "after": tab.address?.absoluteString ?? ""])
        }
    }

    func magnify(in browser: Browser) {
        let answer = channel.send
        // The trackpad's pinch, as WebKit ends it: the page's scale set
        // around a point (in the view, from its top left), or read back
        // with no scale given. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "magnify only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser), let web = tab.built else { answer(Bench.missing(request)); return }
        // ⌘+ and ⌘−'s kind: the page's own zoom, as View › Zoom In sets it.
        if let zoom = request["zoom"] as? Double { tab.magnify(to: CGFloat(zoom)) }
        // `by`: ⌘+ (1.1) and ⌘− as they step; `reset`: ⌘0.
        if let by = request["by"] as? Double { tab.magnify(by: CGFloat(by)) }
        if request["reset"] as? Bool == true { tab.resetZoom() }
        if let scale = request["scale"] as? Double {
            let x = request["x"] as? Double ?? Double(web.bounds.midX)
            let y = request["y"] as? Double ?? Double(web.bounds.midY)
            web.setMagnification(CGFloat(scale), centeredAt: NSPoint(x: x, y: web.isFlipped ? y : Double(web.bounds.height) - y))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            answer(["magnification": Double(web.magnification), "zoom": Double(web.pageZoom),
                    "size": [Double(web.bounds.width), Double(web.bounds.height)], "pdf": tab.showsPDF])
        }
    }

    func wheel(in browser: Browser) {
        let answer = channel.send
        // Two fingers on the trackpad over the page, any way: DX, DY
        // points in STEPS events over MS milliseconds, with a trackpad's
        // phases and, if asked, a glide after. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "wheel only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser), let web = tab.built else { answer(Bench.missing(request)); return }
        let dx = request["dx"] as? Double ?? 0, dy = request["dy"] as? Double ?? 0
        let steps = max(2, request["steps"] as? Int ?? 10)
        let ms = max(1, request["ms"] as? Double ?? 200)
        let glide = request["glide"] as? Int ?? 0
        let middle = web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), to: nil)
        let over = CGPoint(x: middle.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - middle.y)
        func send(_ phase: Int64, _ momentum: Int64, _ x: Double, _ y: Double) {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return }
            cg.location = over
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: x)
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(y))
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(x))
            if let event = NSEvent(cgEvent: cg) { web.scrollWheel(with: event) }
        }
        send(128, 0, 0, 0)
        send(1, 0, 0, 0)
        let each = ms / 1000 / Double(steps)
        // "lead" / "leadX": initial deltas in three events first, a gesture
        // setting off slightly one way before continuing another.
        let lead = request["lead"] as? Double ?? 0
        let leadX = request["leadX"] as? Double ?? 0
        let leadSteps = (lead == 0 && leadX == 0) ? 0 : 3
        for _ in 0..<leadSteps { send(2, 0, leadX / 3, lead / 3) }
        for n in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + each * Double(n)) {
                send(2, 0, dx / Double(steps), dy / Double(steps))
                if n == steps { send(4, 0, 0, 0) }
            }
        }
        for n in 0..<glide {
            DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000 + 0.016 * Double(n + 1)) {
                let k = pow(0.85, Double(n + 1))
                send(0, n == 0 ? 1 : (n == glide - 1 ? 3 : 2), dx / Double(steps) * k, dy / Double(steps) * k)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000 + 0.016 * Double(glide) + 0.5) {
            answer(["ok": true])
        }
    }

    func topStroke(in browser: Browser) {
        let answer = channel.send
        // Two fingers up or down (DY), or sideways (DX), over the row of
        // tabs across the top, at "x" points along the run (its middle
        // without), handed in as AppKit hands a trackpad's events: to the
        // space swipe's monitor first, then to the view under them. Says
        // how far every scroll view there moved up or down at most while
        // the fingers went, and where it rests after, with the run's frame
        // before and after. Nothing is shown or brought forward. Test runs only.
        guard Store.testing else { answer(["error": "topstroke only works on a --test run"]); return }
        guard let window = browser.window, let frame = window.contentView?.superview, !browser.prefs.sidebar
        else { answer(["error": "topstroke needs the tabs across the top"]); return }
        let run = browser.topRun.frame
        let height = Double(window.frame.height)
        let x = request["x"].flatMap { $0 as? Double }.map { Double(run.minX) + $0 } ?? Double(run.midX)
        let y = request["y"] as? Double ?? Double(run.midY)
        let point = NSPoint(x: x, y: height - y)
        let dx = request["dx"] as? Double ?? 0, dy = request["dy"] as? Double ?? 0
        let steps = max(2, request["steps"] as? Int ?? 10)
        let ms = max(1, request["ms"] as? Double ?? 200)
        func scrolls(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
        }
        let under = scrolls(in: frame).filter { $0.convert($0.bounds, to: nil).contains(point) }
        let start = under.map { $0.contentView.bounds.origin }
        var most = under.map { _ in 0.0 }
        var mostX = under.map { _ in 0.0 }
        let before = run
        let screen = window.convertPoint(toScreen: point)
        let over = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
        func look() {
            for (k, view) in under.enumerated() {
                let now = view.contentView.bounds.origin
                most[k] = max(most[k], abs(Double(now.y - start[k].y)))
                mostX[k] = max(mostX[k], abs(Double(now.x - start[k].x)))
            }
        }
        func send(_ phase: Int64, _ momentum: Int64, _ x: Double, _ y: Double) {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return }
            cg.location = over
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: x)
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(y))
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(x))
            guard let event = NSEvent(cgEvent: cg) else { return }
            if !browser.windows.swipes.feed(event, in: window, at: point) {
                frame.hitTest(frame.convert(point, from: nil))?.scrollWheel(with: event)
            }
            look()
        }
        send(128, 0, 0, 0)
        send(1, 0, 0, 0)
        let each = ms / 1000 / Double(steps)
        var swiped = 0.0
        for n in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + each * Double(n)) {
                send(2, 0, dx / Double(steps), dy / Double(steps))
                swiped = max(swiped, abs(Double(browser.spaceSwipe)))
                if n == steps { send(4, 0, 0, 0) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000 + 0.8) {
            look()
            answer(["scrolls": under.enumerated().map { k, view -> [String: Any] in
                let rect = view.convert(view.bounds, to: nil)
                return ["rect": [Double(rect.minX), height - Double(rect.maxY), Double(rect.width), Double(rect.height)],
                        "content": [Double(view.documentView?.frame.width ?? 0), Double(view.documentView?.frame.height ?? 0)],
                        "mostY": most[k], "mostX": mostX[k],
                        "restY": Double(view.contentView.bounds.origin.y - start[k].y),
                        "restX": Double(view.contentView.bounds.origin.x - start[k].x),
                        "vertical": view.verticalScrollElasticity.rawValue,
                        "horizontal": view.horizontalScrollElasticity.rawValue]
            },
            "run": [Double(before.minX), Double(before.minY), Double(before.width), Double(before.height)],
            "runAfter": [Double(browser.topRun.frame.minX), Double(browser.topRun.frame.minY),
                         Double(browser.topRun.frame.width), Double(browser.topRun.frame.height)],
            "overflowing": browser.topRun.overflowing, "spaceSwipe": swiped])
        }
    }

    func scrollColumn(in browser: Browser) {
        let answer = channel.send
        // The column's rows and their scroll (Side.swift, idea 443): the
        // room under the pins, what the rows add up to and measure,
        // whether they scroll, and where. "wheel": DY points of a mouse
        // wheel, handed to whatever lies under the middle of the column
        // ("y" from the window's top) as AppKit would hand it, so a row
        // that swallowed the wheel would show. Positive goes down the
        // list. Nothing is shown or brought forward. Test runs only.
        guard let probe = browser.columnProbe else { answer(["error": "columnscroll only works on a --test run"]); return }
        guard let window = browser.window ?? browser.windows.frontWindow, let frame = window.contentView?.superview,
              browser.prefs.sidebar
        else { answer(["error": "columnscroll needs the tabs down the side"]); return }
        let width = Double(browser.prefs.columnWidth), whole = Double(window.frame.width)
        let onRight = browser.prefs.sidePosition == .right
        func scrolls(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
        }
        func column() -> NSScrollView? {
            scrolls(in: frame).first { view in
                let rect = view.convert(view.bounds, to: nil)
                return rect.height > 60 && Double(rect.width) <= width + 1
                    && (onRight ? Double(rect.minX) >= whole - width - 1 : Double(rect.maxX) <= width + 1)
            }
        }
        func report() {
            var out: [String: Any] = ["measured": probe.measured.mapValues(Double.init),
                                      "height": Double(window.frame.height), "scrolls": false,
                                      "lines": probe.keepLines]
            out["all"] = scrolls(in: frame).map { view in
                let rect = view.convert(view.bounds, to: nil)
                return [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
            }
            if let scroll = column(), let document = scroll.documentView {
                out["scrolls"] = true
                out["offset"] = Double(scroll.contentView.bounds.minY)
                out["visible"] = Double(scroll.contentView.bounds.height)
                out["content"] = Double(document.frame.height)
                // The scroll's room from the window's top, as the rows
                // are drawn (SideBar.liveRow), for "live" to be checked in it.
                let rect = scroll.convert(scroll.bounds, to: nil)
                out["room"] = [Double(window.frame.height - rect.maxY), Double(window.frame.height - rect.minY)]
            }
            out["window"] = probe.window.mapValues(Double.init)
            if let id = browser.activeID, let live = probe.liveRows[id] {
                out["live"] = [Double(live.minY), Double(live.maxY)]
            }
            if let row = probe.newTabRow { out["newTab"] = [Double(row.minY), Double(row.maxY)] }
            if browser.editingGroupID != nil, let row = probe.namingRow { out["naming"] = [Double(row.minY), Double(row.maxY)] }
            if let (label, wants) = probe.address, let line = probe.line {
                out["address"] = ["label": [Double(label.minX), Double(label.maxX)],
                                  "line": [Double(line.minX), Double(line.maxX)], "wants": Double(wants),
                                  // full, centred or Arc's pill (#2578).
                                  "look": probe.look?.rawValue ?? ""]
            }
            answer(out)
        }
        // "peek": the column folded away (⌘S) and out over the page, as
        // the pointer at the edge brings it, or back in and unfolded.
        if let out = request["peek"] as? Bool {
            if out != browser.folded { browser.toggleFold() }
            browser.peek(out)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { report() }
            return
        }
        guard let dy = request["wheel"] as? Double else { report(); return }
        let x = onRight ? whole - width / 2 : width / 2
        let y = request["y"] as? Double ?? Double(window.frame.height) / 2
        let point = NSPoint(x: x, y: Double(window.frame.height) - y)
        guard let under = frame.hitTest(frame.convert(point, from: nil)) else { answer(["error": "nothing under the column there"]); return }
        // Notches of 10 points, as a wheel sends them: down the list is
        // the wheel turned towards you, a negative delta.
        var left = dy
        func turn() {
            guard abs(left) > 0.5 else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { report() }
                return
            }
            let step = left > 0 ? min(left, 10) : max(left, -10)
            left -= step
            if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-step), wheel2: 0, wheel3: 0) {
                cg.location = CGPoint(x: window.frame.minX + point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - (window.frame.minY + point.y))
                if let event = NSEvent(cgEvent: cg) { under.scrollWheel(with: event) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { turn() }
        }
        turn()
    }

    func cross(in browser: Browser) {
        let answer = channel.send
        // A tab's cross clicked across the top, as a hand clicks it. The
        // window hands the press and the release to the cross, and lets
        // the tab's own gestures under it hear them too: its press, which
        // brings a tab forward as the button goes down (TabPress), and
        // its click, on the way up (OneClick). A hidden probe's window
        // hands a made event to no view, so both are given here, each
        // asked first, as the tab's gestures ask, whether the click is a
        // cross's (TabClicks.holds). "unguarded": true leaves the
        // asking out, as before #1783: the tab came forward, then closed.
        // The pointer is never over a hidden tab, so the cross is shown
        // as though it were. Which tabs were on screen meanwhile comes
        // back, and whether a video floated.
        guard Store.testing else { answer(["error": "cross only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        guard let window = browser.window, let root = window.contentView?.superview else { answer(["error": "no window"]); return }
        root.layoutSubtreeIfNeeded()
        func cross(in view: NSView) -> CloseClick.Cross? {
            if let found = view as? CloseClick.Cross, found.tab == tab.id { return found }
            for sub in view.subviews { if let found = cross(in: sub) { return found } }
            return nil
        }
        guard let target = cross(in: root) else { answer(["error": "no cross for that tab across the top"]); return }
        target.armed = true
        let guarded = request["unguarded"] as? Bool != true
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                               pressure: type == .leftMouseUp ? 0 : 1)
        }
        var seen: [String] = []
        let watch = browser.$activeID.sink { id in
            if let id, let short = browser.tabs.first(where: { $0.id == id }).map(Bench.short) { seen.append(short) }
        }
        let before = browser.tabs.count
        var heard: [String] = []
        let clicks = browser.windows.tabDrag.clicks
        clicks.newPress()
        guard let down = event(.leftMouseDown) else { answer(["error": "no event"]); return }
        target.mouseDown(with: down)
        // The tab's press.
        if !guarded || !clicks.holds(down) {
            heard.append("press")
            browser.clearTabSelection()
            browser.select(tab)
        }
        channel.keep(Just(()).delay(for: .milliseconds(80), scheduler: DispatchQueue.main).sink {
            guard let up = event(.leftMouseUp) else { answer(["error": "no event"]); return }
            target.mouseUp(with: up)
            // The tab's click, which the press made the live one.
            if !guarded || !clicks.holds(up) {
                heard.append("click")
                if browser.tabs.contains(where: { $0.id == tab.id }), browser.activeID != tab.id { browser.select(tab) }
            }
            let wait = request["wait"] as? Double ?? 1.5
            channel.keep(Just(()).delay(for: .seconds(wait), scheduler: DispatchQueue.main).sink {
                watch.cancel()
                answer(["closed": !browser.tabs.contains { $0.id == tab.id },
                        "tabsBefore": before, "tabsAfter": browser.tabs.count, "heard": heard,
                        "active": browser.active.map(Bench.short) ?? "", "seen": seen,
                        "showing": browser.floater.showing,
                        "floating": browser.tabs.first { $0.id == browser.floating }.map(Bench.short) ?? "",
                        "later": clicks.holds(nil, now: ProcessInfo.processInfo.systemUptime)])
            })
        })
    }
}
