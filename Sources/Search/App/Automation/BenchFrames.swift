import AppKit
import Combine
import WebKit

/// One off-screen stage per bench. Both commands run only in a hidden
/// test process. The command's subscription returns the stage even if a
/// page never answers or the session is stopped while measuring.
@MainActor
final class BenchFrames {
    private var measuring = false
    private lazy var hall: NSWindow = {
        let hall = NSWindow(contentRect: NSRect(x: -20000, y: -22000, width: 100, height: 100),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        hall.isReleasedWhenClosed = false
        hall.isExcludedFromWindowsMenu = true
        hall.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        hall.hasShadow = false
        // Left out of the hiding. It also keeps AppKit from taking
        // the little window, closing, for the last one and quitting.
        hall.canHide = false
        return hall
    }()

    private func lend(in window: NSWindow, web: WKWebView) -> AnyCancellable? {
        guard !measuring else { return nil }
        func stages(in view: NSView) -> [StageView] {
            (view as? StageView).map { [$0] } ?? view.subviews.flatMap(stages)
        }
        guard let root = window.contentView,
              let stage = stages(in: root).filter({ !$0.isHiddenOrHasHiddenAncestor })
                  .max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }),
              let home = stage.superview
        else { return nil }
        measuring = true
        hall.setFrame(NSRect(x: -20000, y: -22000, width: stage.frame.width, height: stage.frame.height), display: false)
        hall.orderBack(nil)
        let place = stage.frame
        let after = home.subviews.firstIndex(of: stage).flatMap { home.subviews.indices.contains($0 + 1) ? home.subviews[$0 + 1] : nil }
        stage.removeFromSuperview()
        stage.frame = NSRect(origin: .zero, size: place.size)
        hall.contentView?.addSubview(stage)
        let detected = NativePiP.occlusionDetectionEnabled(web)
        NativePiP.setOcclusionDetection(web, enabled: false)
        return AnyCancellable { [self] in
            defer { hall.orderOut(nil); measuring = false }
            NativePiP.setOcclusionDetection(web, enabled: detected)
            guard stage.superview === hall.contentView else { return }
            stage.removeFromSuperview()
            stage.frame = place
            if let after, after.superview === home {
                home.addSubview(stage, positioned: .below, relativeTo: after)
            } else {
                home.addSubview(stage)
            }
        }
    }

    func rate(_ request: [String: Any], in browser: Browser, reply: AutomationReply) {
        // How often the tab on screen gets an animation frame: its
        // requestAnimationFrame callbacks counted for a second or two.
        // A hidden app draws nothing, so the tab's stage is lent to the
        // borderless window off every screen, as `film float` does, with
        // WebKit told not to count it as covered; then it goes back. The
        // probe stays hidden throughout. Only from a probe started hidden.
        guard Store.testing else { reply.send(["error": "rate only works on a --test run"]); return }
        guard NSApp.isHidden else { reply.send(["error": "rate needs a probe started hidden"]); return }
        guard let window = browser.window ?? browser.windows.frontWindow, let tab = browser.active, let web = tab.built
        else { reply.send(["error": "rate needs a tab on screen with a page"]); return }
        guard let stage = lend(in: window, web: web) else { return reply.send(["error": "no stage in the window"]) }
        reply.keep(stage)
        let seconds = min(4, max(0.5, request["seconds"] as? Double ?? 2))
        // Half a second to settle in the window, then counted.
        let count = """
        return await new Promise(function (done) {
          var times = [], t0 = 0;
          function frame(t) {
            if (!t0) t0 = t;
            times.push(t);
            if (t - t0 < \(Int(seconds * 1000))) requestAnimationFrame(frame);
            else done({ frames: times.length - 1, ms: t - t0, visible: document.visibilityState,
                        gaps: times.slice(1).map(function (x, i) { return Math.round((x - times[i]) * 10) / 10; }) });
          }
          setTimeout(function () { requestAnimationFrame(frame); }, 500);
          setTimeout(function () { done({ frames: times.length ? times.length - 1 : 0, ms: times.length ? times[times.length - 1] - times[0] : 0,
                                          visible: document.visibilityState, gaps: [], timedOut: true }); }, \(Int(seconds * 1000) + 3000));
        });
        """
        let samples = Future<Any, Error> { resolve in
            web.callAsyncJavaScript(count, arguments: [:], in: nil, in: .page) { resolve($0) }
        }
        reply.keep(samples.sink(receiveCompletion: { [weak reply] completion in
            if case .failure(let error) = completion {
                stage.cancel()
                reply?.send(["error": error.localizedDescription])
            }
        }, receiveValue: { [weak reply] value in
            stage.cancel()
            guard let found = value as? [String: Any] else {
                reply?.send(["error": "no answer from the page"])
                return
            }
            let frames = (found["frames"] as? NSNumber)?.doubleValue ?? 0
            let ms = (found["ms"] as? NSNumber)?.doubleValue ?? 0
            let gaps = (found["gaps"] as? [NSNumber] ?? []).map(\.doubleValue).sorted()
            reply?.send([
                    "mode": browser.prefs.fastPages.rawValue,
                    "fps": ms > 0 ? (frames / ms * 10000).rounded() / 10 : 0,
                    "medianGap": gaps.isEmpty ? 0 : gaps[gaps.count / 2],
                    "frames": Int(frames), "visible": found["visible"] as? String ?? "",
                    "timedOut": found["timedOut"] as? Bool ?? false,
                    "screenHz": window.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 0,
                    "url": web.url?.absoluteString ?? ""])
        }))
    }

    func film(_ request: [String: Any], in browser: Browser, reply: AutomationReply) {
        // The video going out into its floating window, or back into its
        // tab (#257), recorded by the page itself on every frame it
        // draws: the size it is laid out at, the video's box in it, and
        // whether everything else is out of the way. Beside it, how much
        // of the view it is in the video fills.
        //
        // Only from a probe started hidden, and it stays hidden. The
        // little window opens off every screen, and the tab's stage is
        // lent to a borderless window off every screen for the filming;
        // those two are left out of the hiding, so WebKit draws the page
        // in them as it would for a person. (Showing the app instead,
        // with the browser's window moved off the screens, put that
        // window back on one: a titled window is put on a screen as it
        // is shown.)
        guard Store.testing else { reply.send(["error": "film only works on a --test run"]); return }
        guard NSApp.isHidden else { reply.send(["error": "film float needs a probe started hidden"]); return }
        guard let window = browser.windows.frontWindow, let path = request["path"] as? String, !path.isEmpty
        else { reply.send(["error": "film float needs the browser's window (bench window) and a path"]); return }
        let out = request["action"] as? String == "float"
        let floated = browser.floating.flatMap { id in browser.tabs.first { $0.id == id } }
        guard let tab = out ? browser.active : floated, out != browser.floater.showing
        else { reply.send(["error": out ? "already floating, or no tab" : "nothing is floating"]); return }
        // How it goes: ⇧⌘P (the default), going to another tab and back
        // ("switch", Settings › Float the video when you switch tabs), or
        // another app coming forward and Search again ("app"). A page the
        // bench serves itself is taken for a player's, for those two.
        let via = request["via"] as? String ?? "key"
        let target = out ? browser.tabs.first { $0.id != tab.id && !$0.isBlank && !$0.asleep } : tab
        if via == "switch", target == nil { reply.send(["error": "film float via switch needs another tab"]); return }
        if via != "key", let host = tab.address?.host() { browser.floater.benchHosts.insert(host) }
        let web = tab.web
        guard let stage = lend(in: window, web: web) else { return reply.send(["error": "no stage in the window"]) }
        reply.keep(stage)
        let hall = self.hall
        let seconds = min(4, max(0.1, request["seconds"] as? Double ?? 1))
        browser.floater.benchAway = NSPoint(x: -20000, y: -20000)
        let record = """
        (function () {
          var log = window.__benchFilm = [], t0 = performance.now();
          window.__benchWall = Date.now();
          function look() {
            var v = document.querySelector('[data-office-float]');
            if (!v) {
              var all = document.querySelectorAll('video'), most = -1;
              for (var i = 0; i < all.length; i++) {
                var b = all[i].getBoundingClientRect();
                if (b.width * b.height > most) { most = b.width * b.height; v = all[i]; }
              }
            }
            var on = document.documentElement.classList.contains('office-floating') ? 1 : 0;
            var r = v ? v.getBoundingClientRect() : { left: 0, top: 0, width: 0, height: 0 };
            log.push([Math.round(performance.now() - t0), innerWidth, innerHeight, r.left, r.top, r.width, r.height,
                      v ? v.videoWidth : 0, v ? v.videoHeight : 0, on,
                      v && !v.paused ? 1 : 0, document.visibilityState === 'visible' ? 1 : 0]);
          }
          // And each time the float's class comes or goes, the size the
          // page had then.
          var turns = window.__benchTurns = [];
          new MutationObserver(function () {
            var on = document.documentElement.classList.contains('office-floating') ? 1 : 0;
            if (!turns.length || turns[turns.length - 1][3] !== on)
              turns.push([Math.round(performance.now() - t0), innerWidth, innerHeight, on]);
          }).observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
          // Looked at just after each frame is drawn, whatever order the
          // frame's own callbacks — a landing's among them — ran in.
          var drawn = new MessageChannel();
          drawn.port1.onmessage = function () {
            look();
            if (performance.now() - t0 < \(Int(seconds * 1000))) requestAnimationFrame(frame);
          };
          function frame() { drawn.port2.postMessage(0); }
          requestAnimationFrame(frame);
          return true;
        })();
        """
        // Where the page is, from this side, every few hundredths, and
        // what covers it meanwhile: the still over the little window,
        // the picture of the page over its tab.
        var hosts: [[String: any Sendable]] = []
        var started = CACurrentMediaTime()
        var startedWall = Date().timeIntervalSince1970
        // Every size the web view is given on the way, however briefly:
        // each one is a layout WebKit is asked for.
        var sizes: [[Int]] = []
        let posted = web.postsFrameChangedNotifications
        web.postsFrameChangedNotifications = true
        let resized = NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: web)
            .sink { _ in
                let size = web.frame.size
                if sizes.last.map({ $0[1] != Int(size.width) || $0[2] != Int(size.height) }) ?? true {
                    sizes.append([Int((CACurrentMediaTime() - started) * 1000), Int(size.width), Int(size.height)])
                }
            }
        // What WebKit has handed this side to show, as against what the
        // page has laid out: the size of the page's frame in the layers
        // it last sent, and of the video's own layer in them. And the
        // picture itself: drawn by another of WebKit's processes into a
        // layer of its own (`host`, its size, and whether it is shown at
        // that size or stretched to another) inside the one it has been
        // given room in (`room`). The two disagree while that process has
        // still to draw at the new size.
        func drawn() -> [String: [Int]] {
            var frame: CGSize?, video: CGSize?, host: [Int] = [], room: [Int] = []
            func walk(_ layer: CALayer) {
                let name = layer.name ?? ""
                if frame == nil, name == "frame clipping" { frame = layer.bounds.size }
                if host.isEmpty, "\(type(of: layer))" == "CALayerHost", let player = layer.superlayer,
                   "\(type(of: player))" == "WebAVPlayerLayer" {
                    host = [Int(layer.bounds.width), Int(layer.bounds.height), CATransform3DIsIdentity(layer.transform) ? 1 : 0]
                    room = [Int(player.bounds.width), Int(player.bounds.height)]
                }
                if name.contains(" VIDEO "), layer.bounds.width * layer.bounds.height > (video.map { $0.width * $0.height } ?? -1) {
                    video = layer.bounds.size
                }
                layer.sublayers?.forEach(walk)
            }
            if let root = web.layer { walk(root) }
            return ["page": frame.map { [Int($0.width), Int($0.height)] } ?? [], "video": video.map { [Int($0.width), Int($0.height)] } ?? [],
                    "host": host, "room": room]
        }
        // Each time round the run loop that the page is in no window at
        // all: too brief, some of them, for the samples to catch.
        var unwindowed: [Int] = []
        let looking = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { _, _ in
            MainActor.assumeIsolated {
                let now = Int((CACurrentMediaTime() - started) * 1000)
                if web.window == nil, unwindowed.last != now { unwindowed.append(now) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), looking, .commonModes)
        let observations = AnyCancellable {
            resized.cancel()
            web.postsFrameChangedNotifications = posted
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), looking, .commonModes)
        }
        reply.keep(observations)
        func sample() -> NSSize {
            let showing = NSApp.windows.filter { w in w.isVisible && NSScreen.screens.contains { $0.frame.intersects(w.frame) } }
            if !showing.isEmpty { NSApp.hide(nil) }
            let view = web.bounds.size
            hosts.append(["t": Int((CACurrentMediaTime() - started) * 1000),
                          // "held": kept unseen by its stage on the way out (see StageView.keep).
                          "in": web.window === hall ? (web.alphaValue == 0 ? "held" : "tab") : web.window == nil ? "none" : "float",
                          "view": [Int(view.width), Int(view.height)], "showing": showing.map { "\(type(of: $0))" },
                          "still": browser.floater.covered ? (browser.floater.coveredByStill ? "frame" : "black") : "none",
                          "cover": tab.cover != nil, "drawn": drawn()])
            return view
        }
        // A video paused while its page was out of sight — WebKit stops
        // a muted one nobody can see — started again, now that it can
        // be seen: in the page's own world, through its player where it
        // has one (YouTube's pauses a video started behind its back).
        // Then the page draws a few frames where it is, and moves.
        let start = """
        (function () {
          var v = document.querySelector('video'), p = document.getElementById('movie_player');
          if (!\(out) || !v || !v.paused) return 0;
          v.muted = true;
          if (p && p.playVideo) { if (p.mute) p.mute(); p.playVideo(); } else v.play();
          return 1;
        })();
        """
        let playing = Future<Bool, Never> { resolve in
            web.evaluateJavaScript(start) { result, _ in resolve(.success(result as? Int == 1)) }
        }
        let observation = playing
            .flatMap { restarted in
                Just(()).delay(for: .seconds(restarted ? 1 : 0), scheduler: DispatchQueue.main)
            }
            .flatMap { web.evaluation(record) }
            .delay(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .flatMap { _ in
                started = CACurrentMediaTime()
                startedWall = Date().timeIntervalSince1970
                _ = sample()
                switch via {
                case "switch": if let target { browser.select(target) }
                case "app":
                    let away = browser.prefs.floatsAway
                    browser.prefs.floatsAway = true
                    if out { browser.appLeft() } else { browser.appBack() }
                    browser.prefs.floatsAway = away
                default: browser.toggleFloat()
                }
                return Timer.publish(every: 0.016, on: .main, in: .common).autoconnect()
                    .map { _ in sample() }
                    .first { _ in CACurrentMediaTime() - started >= seconds }
            }
            .flatMap { view in
                observations.cancel()
                return web.evaluation("[window.__benchFilm, window.__benchTurns, window.__benchWall]")
                    .map { (view, $0) }
            }
        reply.keep(observation.sink { [weak reply] view, found in
            stage.cancel()
            let both = found as? [Any] ?? []
            let rows = (both.first as? [[Any]] ?? []).map { $0.map { ($0 as? NSNumber)?.doubleValue ?? 0 } }
            // Added to a frame's or a turn's time, puts it on the
            // hosts' clock, which starts as the float is asked for.
            let shift = both.count > 2 ? Int(((both[2] as? NSNumber)?.doubleValue ?? 0) - startedWall * 1000) : 0
            let turns = (both.count > 1 ? both[1] as? [[Any]] ?? [] : []).map { $0.map { ($0 as? NSNumber)?.intValue ?? 0 } }
            let fill = { (part: CGFloat, whole: CGFloat) in whole > 0 ? (part / whole * 1000).rounded() / 1000 : 0 }
            let frames: [[String: any Sendable]] = rows.filter { $0.count == 12 }.map { n in
                // The picture inside the video's box, fitted as
                // `contain` fits it, cut to what both the page
                // and the view it ends up in show.
                var picture = NSRect(x: n[3], y: n[4], width: n[5], height: n[6])
                if n[7] > 0, n[8] > 0, n[5] > 0, n[6] > 0 {
                    let scale = min(n[5] / n[7], n[6] / n[8])
                    picture = NSRect(x: n[3] + (n[5] - n[7] * scale) / 2, y: n[4] + (n[6] - n[8] * scale) / 2,
                                     width: n[7] * scale, height: n[8] * scale)
                }
                let seen = picture.intersection(NSRect(x: 0, y: 0, width: min(n[1], view.width), height: min(n[2], view.height)))
                return ["t": Int(n[0]), "page": [Int(n[1]), Int(n[2])], "video": [Int(n[5].rounded()), Int(n[6].rounded())],
                        "isolated": n[9] == 1, "playing": n[10] == 1, "seen": n[11] == 1,
                        "fill": seen.isNull ? [0, 0] : [fill(seen.width, view.width), fill(seen.height, view.height)]]
            }
            let result: [String: any Sendable] = [
                "view": [Int(view.width), Int(view.height)], "frames": frames, "hosts": hosts,
                "sizes": sizes, "turns": turns, "shift": shift, "unwindowed": unwindowed
            ]
            let file = URL(fileURLWithPath: path + ".json")
            let writing = Task(priority: .utility) { [weak reply] in
                do {
                    try await Self.write(result, to: file)
                    reply?.send(["frames": frames.count, "saved": file.path])
                } catch {
                    reply?.send(["error": error.localizedDescription])
                }
            }
            reply?.keep(AnyCancellable { writing.cancel() })
        })
    }

    private nonisolated static func write(_ result: [String: any Sendable], to file: URL) async throws {
        try Task.checkCancellation()
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted])
        try Task.checkCancellation()
        try data.write(to: file, options: .atomic)
    }
}
