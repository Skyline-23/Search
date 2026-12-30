import AppKit
import Combine
import WebKit

extension Bench.Invocation {
    func pauseCapture(in browser: Browser) {
        let answer = channel.send
        // A tab's camera or microphone mark pressed, or its menu item
        // chosen (CaptureSign.swift): "device" camera or microphone,
        // "paused" true or false. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "pause-capture only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        let paused = request["paused"] as? Bool ?? true
        switch request["device"] as? String {
        case "camera": tab.pauseCamera(paused)
        case "microphone": tab.pauseMicrophone(paused)
        default: answer(["error": "pause-capture needs a device: camera or microphone"]); return
        }
        answer(["ok": true])
    }

    func copyImage(in browser: Browser) {
        let answer = channel.send
        // What Copy Image would put on the pasteboard, without putting it
        // there: the picture at an address, read as the menu reads it.
        guard Store.testing else { answer(["error": "image-data only works on a --test run"]); return }
        guard let tab = (request["id"] as? String).flatMap({ id in browser.tabs.first { $0.id.uuidString.lowercased().hasPrefix(id) } }) ?? browser.active,
              let text = request["url"] as? String, let url = URL(string: text)
        else { answer(["error": "image-data needs a url"]); return }
        Task {
            let data = await browser.imageData(at: url, in: tab)
            let image = data.flatMap { NSImage(data: $0) }
            answer(["bytes": data?.count ?? 0, "image": image.map { [Int($0.size.width), Int($0.size.height)] } ?? []])
        }
    }

    func animating(in browser: Browser) {
        let answer = channel.send
        // What in the window keeps animating while nothing else moves:
        // every layer carrying a Core Animation animation, and whether
        // it is shown — none of it, nor any layer over it, hidden or
        // wholly transparent — and runs for ever, as a loading tab's
        // ring does. A shown one draws the window again at every frame
        // for as long as it runs (idea 847). Test runs only.
        guard Store.testing else { answer(["error": "animating only works on a --test run"]); return }
        guard let root = (browser.window ?? browser.windows.frontWindow)?.contentView?.superview?.layer
        else { answer(["error": "no window"]); return }
        var found: [[String: Any]] = []
        func walk(_ layer: CALayer, shown: Bool) {
            let shown = shown && !layer.isHidden && layer.opacity > 0
            if let keys = layer.animationKeys(), !keys.isEmpty {
                let forever = keys.contains { key in
                    guard let animation = layer.animation(forKey: key) else { return false }
                    return animation.repeatCount > 1e6 || animation.repeatDuration > 1e6 || animation.duration > 1e6
                }
                let place = layer.convert(layer.bounds, to: root)
                found.append(["keys": keys, "shown": shown, "forever": forever,
                              "x": Int(place.minX), "y": Int(place.minY),
                              "width": Int(place.width), "height": Int(place.height)])
            }
            for sublayer in layer.sublayers ?? [] { walk(sublayer, shown: shown) }
        }
        walk(root, shown: true)
        answer(["animations": found,
                "shownForever": found.filter { $0["shown"] as? Bool == true && $0["forever"] as? Bool == true }.count])
    }

    func layerShot(in browser: Browser) {
        let answer = channel.send
        // The window's layers as Core Animation holds them, without
        // asking any view to draw: what was last handed to the window
        // server, stale or not (film, by drawing the views afresh, shows
        // what they would draw now). "frames" pictures "every" seconds
        // apart; after the first, "action": "space" (⌃N to "index"),
        // "swipe" (two fingers, "dx"). "stage": the window first staged
        // off every screen (FoldFrames.stage), so it is drawn and its
        // glides run at the display's pace. Test runs, hidden, only.
        guard Store.testing, NSApp.isHidden else { answer(["error": "layershot is for hidden test runs"]); return }
        guard let window = browser.window, let root = window.contentView?.superview, let top = root.layer,
              let path = request["path"] as? String else { answer(["error": "layershot needs the window and a path"]); return }
        if request["stage"] as? Bool == true, !FoldFrames.stage(window) { answer(["error": "the window would have shown"]); return }
        let atLanding = request["action"] as? String == "space" && request["atLanding"] as? Bool == true
        let count = min(60, max(1, request["frames"] as? Int ?? 10))
        let every = min(1, max(0.005, request["every"] as? Double ?? 1.0 / 60))
        let scale = window.backingScaleFactor
        let started = CACurrentMediaTime()
        var shots: [[String: Any]] = []
        var pictures: [(Int, CGImage)] = []
        func finish() {
            for (at, image) in pictures {
                let file = path + String(format: "-%02d.png", at)
                if let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
                   (try? data.write(to: URL(fileURLWithPath: file))) != nil { shots[at]["file"] = file }
            }
            answer(["frames": shots, "scale": Double(scale)])
        }
        func capture() {
            let size = top.bounds.size
            // The column's side: the window's first 420 points across,
            // or with "wide" all of it.
            let across = request["wide"] as? Bool == true ? size.width : min(size.width, 420)
            let w = Int(across * scale), h = Int(size.height * scale)
            let shot: [String: Any] = ["t": Int((CACurrentMediaTime() - started) * 1000), "space": browser.space.name]
            if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.scaleBy(x: scale, y: scale)
                top.render(in: ctx)
                // Written once the filming is over.
                if let image = ctx.makeImage() { pictures.append((shots.count, image)) }
            }
            shots.append(shot)
        }
        func take(_ index: Int) {
            guard index < count else { return finish() }
            capture()
            if index == 0 {
                switch request["action"] as? String {
                case "fold": browser.toggleFold()
                case "peek": browser.peek(true)
                case "unpeek": browser.peek(false)
                case "space":
                    if atLanding {
                        // The preview requires a glide even on a Mac using Reduce Motion.
                        let reduced = browser.prefs.motion.testReduceMotion
                        browser.prefs.motion.testReduceMotion = false
                        var watch: AnyCancellable?
                        // @Published sends before the change. Picture the layers already
                        // drawn for the incoming space while the old one is still active.
                        watch = browser.$spaceID.dropFirst().first().sink { _ in
                            watch = nil
                            capture()
                            DispatchQueue.main.async {
                                window.contentView?.layoutSubtreeIfNeeded()
                                window.displayIfNeeded()
                                capture()
                                browser.prefs.motion.testReduceMotion = reduced
                                finish()
                            }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                            guard watch != nil else { return }
                            watch = nil
                            browser.prefs.motion.testReduceMotion = reduced
                            answer(["error": "space did not change"])
                        }
                    }
                    // Slid in through the map, as on screen.
                    browser.windows.swipes.glidesHidden = true
                    browser.switchSpace(index: (request["index"] as? Int ?? 1) - 1)
                    browser.windows.swipes.glidesHidden = false
                    if atLanding { return }
                case "swipe":
                    let dx = request["dx"] as? Double ?? -160
                    browser.windows.swipes.start(for: browser)
                    browser.windows.swipes.began()
                    for step in 0..<8 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) / 60) { browser.windows.swipes.moved(along: dx / 8) }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8.0 / 60) { browser.windows.swipes.ended() }
                default: break
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + every) { take(index + 1) }
        }
        take(0)
    }

    func film(in browser: Browser) {
        let answer = channel.send
        // The whole window, title bar and lights included, drawn every few
        // hundredths of a second while something animates — what a person
        // would see of it, from a probe started hidden that nobody sees.
        // The lights' own slide is a Core Animation one, which a drawing
        // doesn't show: where they are is reported beside each frame.
        guard Store.testing else { answer(["error": "film only works on a --test run"]); return }
        guard let window = browser.window ?? browser.windows.frontWindow, let frame = window.contentView?.superview,
              let path = request["path"] as? String, !path.isEmpty
        else { answer(["error": "film needs something to do and a path"]); return }
        if request["action"] as? String == "select", Bench.find(request, in: browser) == nil {
            answer(Bench.missing(request)); return
        }
        let count = min(60, max(1, request["frames"] as? Int ?? 14))
        let every = min(0.5, max(0.01, request["every"] as? Double ?? 0.03))
        // The column's corner — the lights, the pins, the first rows — is
        // what moves; the whole window would take longer to draw than a
        // frame lasts. Written out once the filming is over.
        // With "bottom", the column's foot instead; with "whole", all of it.
        let corner = request["whole"] as? Bool == true ? frame.bounds
            : request["bottom"] as? Bool == true
            ? NSRect(x: 0, y: 0, width: min(380, frame.bounds.width), height: 200)
            : NSRect(x: 0, y: frame.bounds.height - 460, width: min(380, frame.bounds.width), height: 460)
        // The pages under it take a third of a second each to draw into a
        // picture, longer than the whole animation: they sit the filming
        // out, and come back after.
        func pages(in view: NSView) -> [NSView] { view is WKWebView ? [view] : view.subviews.flatMap(pages) }
        let resting = pages(in: frame).filter { !$0.isHidden }
        resting.forEach { $0.isHidden = true }
        var shots: [[String: Any]] = []
        var pictures: [NSBitmapImageRep] = []
        let started = CACurrentMediaTime()
        func take(_ index: Int) {
            guard index < count else {
                resting.forEach { $0.isHidden = false }
                for (index, picture) in pictures.enumerated() {
                    let file = path + String(format: "-%02d.png", index)
                    if let data = picture.representation(using: .png, properties: [:]),
                       (try? data.write(to: URL(fileURLWithPath: file))) != nil { shots[index]["file"] = file }
                }
                answer(["frames": shots])
                return
            }
            var shot: [String: Any] = ["t": Int((CACurrentMediaTime() - started) * 1000)]
            if let picture = frame.bitmapImageRepForCachingDisplay(in: corner) {
                frame.cacheDisplay(in: corner, to: picture)
                pictures.append(picture)
            }
            if let bar = Fold.titlebar(in: browser.windows.frontWindow) {
                let moved = bar.layer?.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0
                let lifted = bar.layer?.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat ?? 0
                shot["lights"] = ["hidden": bar.isHidden, "x": Int(moved.rounded()), "y": Int(lifted.rounded()),
                                  "flipped": bar.superview?.isFlipped ?? false]
            }
            shots.append(shot)
            DispatchQueue.main.asyncAfter(deadline: .now() + every) { take(index + 1) }
        }
        take(0)
        switch request["action"] as? String {
        case "peek": browser.peek(true)
        case "unpeek": browser.peek(false)
        case "fold": browser.toggleFold()
        // The foot's button that lays every space out (SpacesSpread.swift).
        case "spread": browser.toggleSpacesSpread()
        // A panel dragged onto another's place (SpreadDrop): "from" and
        // "to", the spaces' places from 1.
        // A panel's name double-clicked and typed over (SpreadPanel):
        // "index", the space's place from 1, and "name".
        case "spreadRename":
            if let index = request["index"] as? Int, browser.spaces.indices.contains(index - 1) {
                browser.renameFromSpread(browser.spaces[index - 1].id, to: request["name"] as? String ?? "")
            }
        // A panel's icon double-clicked and one picked from its list
        // (SpaceMenu.icons): "index", the space's place from 1, and
        // "icon", the item's name as the list shows it.
        case "spreadIcon":
            if let index = request["index"] as? Int, browser.spaces.indices.contains(index - 1) {
                SpaceMenu.pickIcon(request["icon"] as? String ?? "", for: browser.spaces[index - 1], in: browser)
            }
        // A tab carried from one panel to another's (SpreadDrop): "from"
        // and "to", the spaces' places from 1, and "tab", the tab's
        // place on the "from" panel, from 1, blank tabs left out as the
        // panel leaves them out.
        case "spreadTab":
            let spaces = browser.spaces
            if let from = request["from"] as? Int, let to = request["to"] as? Int, let at = request["tab"] as? Int,
               spaces.indices.contains(from - 1), spaces.indices.contains(to - 1) {
                let source = spaces[from - 1].id
                let row = (source == browser.spaceID ? browser.tabs : browser.parked[source]?.tabs ?? []).filter { !$0.isBlank }
                if row.indices.contains(at - 1) {
                    browser.moveFromSpread(row[at - 1].id, from: source, to: spaces[to - 1].id)
                }
            }
        // A tab carried over another on its own panel (SpreadDrop): "space",
        // the space's place from 1, and "from" and "to", the two tabs'
        // places on the panel, from 1, blank tabs left out.
        case "spreadOrder":
            let spaces = browser.spaces
            if let index = request["space"] as? Int, spaces.indices.contains(index - 1),
               let from = request["from"] as? Int, let to = request["to"] as? Int {
                let space = spaces[index - 1].id
                let row = (space == browser.spaceID ? browser.tabs : browser.parked[space]?.tabs ?? []).filter { !$0.isBlank }
                if row.indices.contains(from - 1), row.indices.contains(to - 1) {
                    browser.reorderInSpread(row[from - 1].id, onto: row[to - 1].id, in: space)
                }
            }
        // A tab's cross on its panel (SpreadRow): "space", the space's
        // place from 1, and "tab", the tab's place on the panel, from 1,
        // blank tabs left out.
        case "spreadClose":
            let spaces = browser.spaces
            if let index = request["space"] as? Int, spaces.indices.contains(index - 1), let at = request["tab"] as? Int {
                let space = spaces[index - 1].id
                let row = (space == browser.spaceID ? browser.tabs : browser.parked[space]?.tabs ?? []).filter { !$0.isBlank }
                if row.indices.contains(at - 1) { browser.closeFromSpread(row[at - 1].id, in: space) }
            }
        // A space's groups on its panel (SpreadGroupHeading): "op" is
        // add, rename ("name"), toggle, order (onto group "onto"), carry
        // (to space "to"), or into, with "space" the space's
        // place from 1 and "group" the group's place on the panel from 1;
        // into carries tab "tab" of space "from" (places from 1, blanks
        // left out) onto the group's heading.
        case "spreadGroup":
            let spaces = browser.spaces
            guard let index = request["space"] as? Int, spaces.indices.contains(index - 1) else { break }
            let space = spaces[index - 1].id
            let groups = browser.spreadGroups(space)
            let group = (request["group"] as? Int).flatMap { groups.indices.contains($0 - 1) ? groups[$0 - 1].id : nil }
            switch request["op"] as? String {
            case "add": browser.addGroupInSpread(space)
            case "rename": if let group { browser.renameGroupInSpread(group, in: space, to: request["name"] as? String ?? "") }
            case "toggle": if let group { browser.toggleGroupInSpread(group, in: space) }
            // Its heading carried along its own panel onto group "onto"'s
            // (place on the panel from 1).
            case "order":
                if let group, let onto = request["onto"] as? Int, groups.indices.contains(onto - 1) {
                    browser.reorderGroupInSpread(group, onto: groups[onto - 1].id, in: space)
                }
            // Its heading carried onto space "to"'s panel (place from 1).
            case "carry":
                if let group, let to = request["to"] as? Int, spaces.indices.contains(to - 1) {
                    browser.moveGroup(group, from: space, toSpace: spaces[to - 1].id)
                }
            case "into":
                if let group, let from = request["from"] as? Int, spaces.indices.contains(from - 1), let at = request["tab"] as? Int {
                    let source = spaces[from - 1].id
                    let row = (source == browser.spaceID ? browser.tabs : browser.parked[source]?.tabs ?? []).filter { !$0.isBlank }
                    if row.indices.contains(at - 1) { browser.groupFromSpread(row[at - 1].id, from: source, into: group, in: space) }
                }
            default: break
            }
        case "spreadMove":
            let spaces = browser.spaces
            if let from = request["from"] as? Int, let to = request["to"] as? Int,
               spaces.indices.contains(from - 1), spaces.indices.contains(to - 1) {
                browser.moveSpaceInSpread(spaces[from - 1].id, onto: spaces[to - 1].id)
            }
        // The column let go at a width, as its edge is (sidebar.doorsUp).
        case "width": browser.prefs.sideWidth = CGFloat(request["width"] as? Double ?? Double(Metrics.side))
        case "select": if let tab = Bench.find(request, in: browser) { browser.select(tab, taking: true) }
        case "swipe":
            // Two fingers along the column, a step every frame for the
            // first eight, then let go: the next space coming in, as a
            // hand brings it (dx, default -160).
            let dx = request["dx"] as? Double ?? -160
            browser.windows.swipes.start(for: browser)
            browser.windows.swipes.began()
            for step in 0..<8 {
                DispatchQueue.main.asyncAfter(deadline: .now() + every * Double(step)) {
                    browser.windows.swipes.moved(along: dx / 8)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + every * 8) { browser.windows.swipes.ended() }
        case "space":
            // ⌃N to the Nth space ("index", from 1), as the key makes it,
            // slid in as on screen.
            browser.windows.swipes.glidesHidden = true
            browser.switchSpace(index: (request["index"] as? Int ?? 1) - 1)
            browser.windows.swipes.glidesHidden = false
        default: break
        }
    }

    func pdf(in browser: Browser) {
        let answer = channel.send
        // The page on screen as File › Export as PDF… makes it, without
        // a save panel. A test path only: a real browser never lets the
        // bench write a file chosen behind its person's back.
        guard Store.testing else { answer(["error": "pdf only works on a --test run"]); return }
        guard let path = request["path"] as? String, !path.isEmpty else {
            answer(["error": "pdf needs a path"])
            return
        }
        guard let tab = browser.active else { answer(["error": "page wasn't exported"]); return }
        let file = URL(fileURLWithPath: path)
        channel.keep(browser.exportPDF(tab, to: file).sink { [weak channel] worked in
            channel?.send(worked ? ["saved": file.path] : ["error": "page wasn't exported"])
        })
    }
}
