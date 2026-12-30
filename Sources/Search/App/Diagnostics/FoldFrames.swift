import AppKit
import QuartzCore
import WebKit
import Combine

/// ⌘S pressed over and over in a window that is drawn but never seen, and
/// each slide timed frame by frame (Bench "foldframes", idea 847).
///
/// A hidden probe draws nothing, so its browser window is first staged far
/// off every screen and ordered in there, kept out of the app's hiding, with
/// its pages told they aren't covered: Core Animation and WebKit then draw
/// it at the display's pace as they would on a screen, and nothing shows.
/// It stays staged until the probe quits, so it never comes back on screen.
///
/// For every press, until the column rests: each display frame (a display
/// link on the window), where the column stood at it, so the frames the
/// slide moved on and the gaps between them; each pass of the main run
/// loop and how long it ran; and the window's layers half way through,
/// with those that make the window server draw apart (masks, shadows,
/// filters, rounded clips) and those laid out beyond the window.
@MainActor
enum FoldFrames {
    /// The column already reports its actual row viewport for dragging.
    /// A tab's middle-click view exists only for some layouts (e.g. pins)
    /// and walking the whole view tree per frame perturbs the measurement.
    static func columnX(_ browser: Browser) -> Double? {
        browser.spaceMotion.columnRows.map { Double($0.minX) }
    }

    static func measure(_ browser: Browser, _ request: [String: Any]) async throws -> [String: Any] {
        guard NSApp.isHidden else { return ["error": "foldframes needs a probe started hidden"] }
        guard let window = browser.window else { return ["error": "no window"] }
        if request["census"] as? Bool == true { return census(window) }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return ["error": "no screen"] }
        let times = min(40, max(1, request["times"] as? Int ?? 10))
        let span = request["span"] as? Double ?? 0.6
        let rest = request["rest"] as? Double ?? 0.35
        guard span >= 0, rest >= 0 else { return ["error": "invalid span or rest"] }
        if let slides = request["slides"] as? Bool { browser.prefs.slidesColumn = slides }
        guard stage(window) else { return ["error": "the window would have shown"] }
        // Half a second for WebKit and the column to draw where they now are.
        try await Task.sleep(for: .seconds(0.5))
        var presses: [[String: Any]] = []
        for _ in 0..<times {
            let sample = try await once(browser, window, screen: screen, span: span,
                                        track: request["track"] as? Bool == true)
            presses.append(sample)
            try await Task.sleep(for: .seconds(rest))
        }
        return ["presses": presses, "slides": browser.prefs.slidesColumn,
                "systemRadius": WindowCorners.system, "cards": browser.prefs.cards, "glass": browser.prefs.glass,
                "hz": window.screen?.maximumFramesPerSecond ?? screen.maximumFramesPerSecond,
                "frame": [Int(window.frame.minX), Int(window.frame.minY), Int(window.frame.width), Int(window.frame.height)],
                "atRest": census(window)]
    }

    /// The window far off every screen, ordered in although the app is
    /// hidden, its pages drawing as if seen.
    static func stage(_ window: NSWindow) -> Bool {
        guard Store.testing, NSApp.isHidden else { return false }
        func shows() -> Bool { NSScreen.screens.contains { $0.frame.intersects(window.frame) } }
        if isStaged(window), !shows() { return true }
        let far = NSRect(x: -20000, y: -22000, width: window.frame.width, height: window.frame.height)
        // Clear until it is known to be far off: ordering a titled window in
        // can pull it back onto a screen.
        window.alphaValue = 0
        window.canHide = false
        unconstrain(window)
        window.setFrame(far, display: false)
        window.orderBack(nil)
        if shows() { window.setFrame(far, display: false) }
        guard !shows() else {
            window.orderOut(nil)
            window.canHide = true
            objc_setAssociatedObject(window, mark, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return false
        }
        window.alphaValue = 1
        let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        func pages(_ view: NSView) -> [WKWebView] { ((view as? WKWebView).map { [$0] } ?? []) + view.subviews.flatMap(pages) }
        for web in window.contentView.map(pages) ?? [] where web.responds(to: occlusion) {
            unsafeBitCast(web.method(for: occlusion), to: Setter.self)(web, occlusion, false)
        }
        return true
    }

    /// AppKit keeps a titled window's title bar on some screen as it is
    /// ordered in or moved: for the staged window alone, it is left where
    /// it is put.
    /// The runtime uses the address alone. A boolean on the window dies
    /// with it. A boolean on its class prevents wrapping the method twice.
    private final class StagedWindow {}
    private static var mark: UnsafeMutableRawPointer { associatedObjectKey(StagedWindow.self) }

    private static func isStaged(_ window: NSWindow) -> Bool {
        objc_getAssociatedObject(window, mark) != nil
    }

    private static func unconstrain(_ window: NSWindow) {
        objc_setAssociatedObject(window, mark, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let pick = #selector(NSWindow.constrainFrameRect(_:to:))
        guard let cls = object_getClass(window), let method = class_getInstanceMethod(cls, pick) else { return }
        guard objc_getAssociatedObject(cls, mark) == nil else { return }
        objc_setAssociatedObject(cls, mark, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        typealias Constrain = @convention(c) (NSWindow, Selector, NSRect, NSScreen?) -> NSRect
        let original = unsafeBitCast(method_getImplementation(method), to: Constrain.self)
        let block: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { this, rect, screen in
            isStaged(this) ? rect : original(this, pick, rect, screen)
        }
        class_replaceMethod(cls, pick, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }

    /// Each layer's model state, frame to frame: what the window server is
    /// handed again. Moved (position, bounds, opacity, hidden) and redrawn
    /// (new contents), counted per frame, with who redrew.
    private final class Layers {
        struct State: Equatable { var position: CGPoint; var bounds: CGRect; var opacity: Swift.Float; var hidden: Bool; var contents: UInt }
        var last: [ObjectIdentifier: State] = [:]
        var moved = 0, redrawn = 0, added = 0, maxMoved = 0
        var redrawers: [String: Int] = [:]
        func look(_ top: CALayer) {
            var now: [ObjectIdentifier: State] = [:]
            var movedHere = 0
            func walk(_ layer: CALayer) {
                let state = State(position: layer.position, bounds: layer.bounds, opacity: layer.opacity, hidden: layer.isHidden,
                                  contents: layer.contents.map { UInt(bitPattern: Unmanaged.passUnretained($0 as AnyObject).toOpaque()) } ?? 0)
                let id = ObjectIdentifier(layer)
                now[id] = state
                if let was = last[id] {
                    if was.position != state.position || was.bounds != state.bounds || was.opacity != state.opacity || was.hidden != state.hidden {
                        movedHere += 1
                    }
                    if was.contents != state.contents, state.contents != 0 {
                        redrawn += 1
                        var owner = "-"
                        var l: CALayer? = layer
                        while let at = l { if let d = at.delegate { owner = String(describing: type(of: d)); break }; l = at.superlayer }
                        redrawers["\(owner) \(Int(layer.bounds.width))x\(Int(layer.bounds.height))", default: 0] += 1
                    }
                } else if !last.isEmpty {
                    added += 1
                }
                for sub in layer.sublayers ?? [] { walk(sub) }
            }
            walk(top)
            moved += movedHere
            maxMoved = max(maxMoved, movedHere)
            last = now
        }
    }

    /// One ⌘S, timed for `span` seconds.
    private static func once(_ browser: Browser, _ window: NSWindow, screen: NSScreen, span: Double,
                             track: Bool) async throws -> [String: Any] {
        guard let root = window.contentView?.superview else { return [:] }
        let layers = Layers()
        var pageWidths: [Int] = []
        var timeline: [(at: CFTimeInterval, column: Double)] = []
        var tracked: [[String: Any]] = []
        var start: CFTimeInterval?
        let sampling = DisplaySampling()
        let frames = sampling.timestamps.sink { time in
            timeline.append((time, columnX(browser) ?? .nan))
            if let top = root.layer {
                layers.look(top)
                if let w = browser.active?.built.map({ Int($0.frame.width) }), pageWidths.last != w { pageWidths.append(w) }
            }
            if track, let start {
                var at = geometry(browser, window)
                at["t"] = ((time - start) * 10000).rounded() / 10
                tracked.append(at)
            }
        }
        let observation = sampling.start(on: screen, minimum: 60)
        defer {
            frames.cancel()
            observation.cancel()
        }
        // A quarter second at rest gives the display's actual pace.
        try await Task.sleep(for: .seconds(0.25), tolerance: .zero)
        let restTicks = timeline
        let before = browser.folded
        let started = CACurrentMediaTime()
        start = started
        let cpu0 = cpu()
        browser.toggleFold()
        var middle: [String: Any] = [:]
        let inspect = Just(()).delay(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { middle = census(window) }
        defer { inspect.cancel() }
        try await Task.sleep(for: .seconds(span), tolerance: .zero)
        observation.cancel()
        let cpu1 = cpu()
        let passes = sampling.passes
        let ticks = timeline.filter { $0.at >= started - 0.001 }
        // The frames the column moved on, and the time between them.
        // Not its last point: kept to whole pixels (PixelOffset), the
        // spring's tail moves a half point every few frames, which is
        // the column at rest, not a stall.
        var moves: [CFTimeInterval] = []
        let rest = ticks.last?.column ?? .nan
        for (a, b) in zip(ticks, ticks.dropFirst()) where !a.column.isNaN && !b.column.isNaN && abs(b.column - a.column) > 0.01
            && !(abs(a.column - rest) <= 1) {
            moves.append(b.at)
        }
        let gaps = zip(moves, moves.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
        let tickGaps = zip(ticks, ticks.dropFirst()).map { ($1.at - $0.at) * 1000 }.sorted()
        let restGaps = zip(restTicks, restTicks.dropFirst()).map { ($1.at - $0.at) * 1000 }.sorted()
        func pct(_ xs: [Double], _ p: Double) -> Double {
            xs.isEmpty ? 0 : (xs[min(xs.count - 1, Int(Double(xs.count - 1) * p + 0.5))] * 10).rounded() / 10
        }
        let frameMs = pct(restGaps, 0.5)
        let first = moves.first.map { (($0 - started) * 1000).rounded() } ?? -1
        let last = moves.last.map { (($0 - started) * 1000).rounded() } ?? -1
        return ["folded": browser.folded, "was": before,
              "frameMs": frameMs,
              "ticks": ticks.count, "tickWorst": pct(tickGaps, 1), "tickP95": pct(tickGaps, 0.95),
              "moved": moves.count, "firstMs": first, "lastMs": last,
              "worst": pct(gaps, 1), "p95": pct(gaps, 0.95), "median": pct(gaps, 0.5),
              "passes": passes.count, "busyMs": (passes.reduce(0, +) * 10).rounded() / 10,
              "longestPass": ((passes.max() ?? 0) * 10).rounded() / 10,
              "cpuMs": ((cpu1 - cpu0) * 10000).rounded() / 10,
              "layersMoved": layers.moved, "layersMovedMax": layers.maxMoved, "redrawn": layers.redrawn, "addedLayers": layers.added,
              "redrawers": layers.redrawers, "pageWidths": pageWidths,
              "middle": middle, "track": tracked]
    }

    /// Where the page's card, the column and the window's buttons stand at
    /// this frame, in the window's coordinates with y down: the page as it
    /// is seen — the web view cut by every layer above it that clips, short
    /// of the window's own — the column's left edge, and the buttons'
    /// slide as Core Animation shows it.
    static func geometry(_ browser: Browser, _ window: NSWindow) -> [String: Any] {
        guard let root = window.contentView?.superview, let top = root.layer else { return [:] }
        let height = top.bounds.height
        func flip(_ r: CGRect) -> [Double] {
            [Double(r.minX), Double(height - r.maxY), Double(r.width), Double(r.height)].map { ($0 * 10).rounded() / 10 }
        }
        var out: [String: Any] = ["window": flip(top.bounds)]
        if let web = browser.active?.built, var layer = web.layer {
            var seen = layer.convert(layer.bounds, to: top)
            var radius: CGFloat = 0
            while let up = layer.superlayer, up !== top {
                if up.masksToBounds || up.mask != nil {
                    let clip = up.convert(up.mask?.frame ?? up.bounds, to: top)
                    if clip.width < 10_000 {
                        seen = seen.intersection(clip)
                        radius = max(radius, up.mask?.cornerRadius ?? up.cornerRadius)
                    }
                }
                layer = up
            }
            out["card"] = flip(seen)
            out["radius"] = Double(radius)
            out["page"] = flip(web.convert(web.bounds, to: nil).offsetBy(dx: 0, dy: 0))
            out["pageSize"] = [Double(web.frame.width), Double(web.frame.height)]
        }
        if let x = columnX(browser) { out["column"] = x }
        if let bar = window.standardWindowButton(.closeButton)?.superview, let layer = bar.layer {
            let shown = layer.presentation() ?? layer
            out["lights"] = (shown.value(forKeyPath: "transform.translation.x") as? Double) ?? 0
            out["lightsHidden"] = bar.isHidden
        }
        return out
    }

    /// This process's CPU time so far, in seconds.
    private static func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let t = { (v: timeval) in Double(v.tv_sec) + Double(v.tv_usec) / 1e6 }
        return t(usage.ru_utime) + t(usage.ru_stime)
    }

    /// The window's layers: all of them, those shown, and of those shown the
    /// ones the window server has to draw apart before putting them in, and
    /// those beyond the window's own bounds.
    static func census(_ window: NSWindow) -> [String: Any] {
        guard let top = window.contentView?.superview?.layer else { return [:] }
        let bounds = top.bounds
        var total = 0, shown = 0, masks = 0, shadows = 0, filters = 0, rounded = 0, outside = 0, big = 0
        var kinds: [String: Int] = [:]
        var apart: [String] = []
        var clearBig = 0
        func owner(_ layer: CALayer) -> String {
            var l: CALayer? = layer
            while let at = l {
                if let d = at.delegate { return String(describing: type(of: d)) }
                l = at.superlayer
            }
            return "-"
        }
        func walk(_ layer: CALayer, _ seen: Bool) {
            total += 1
            let seen = seen && !layer.isHidden && layer.opacity > 0
            if seen {
                shown += 1
                if layer.mask != nil { masks += 1; kinds["mask " + String(describing: type(of: layer)), default: 0] += 1 }
                if layer.shadowOpacity > 0, layer.shadowPath == nil { shadows += 1; kinds["shadow " + String(describing: type(of: layer)), default: 0] += 1 }
                if !(layer.filters ?? []).isEmpty || !(layer.backgroundFilters ?? []).isEmpty || layer.compositingFilter != nil {
                    filters += 1; kinds["filter " + String(describing: type(of: layer)), default: 0] += 1
                }
                if layer.masksToBounds, layer.cornerRadius > 0, !(layer.sublayers ?? []).isEmpty { rounded += 1 }
                let place = layer.convert(layer.bounds, to: top)
                if place.width > 0, place.height > 0, !place.intersects(bounds) { outside += 1 }
                if place.width * place.height > bounds.width * bounds.height * 0.5 {
                    big += 1
                    if !layer.isOpaque, layer.contents != nil || layer.backgroundColor != nil { clearBig += 1 }
                }
                let off = layer.mask != nil || (layer.shadowOpacity > 0 && layer.shadowPath == nil)
                    || !(layer.backgroundFilters ?? []).isEmpty || !(layer.filters ?? []).isEmpty
                if off {
                    let what = (layer.mask != nil ? "mask" : "") + (layer.shadowOpacity > 0 ? "shadow\(layer.shadowOpacity)r\(Int(layer.shadowRadius))a\(layer.shadowColor?.alpha ?? -1)" : "")
                        + (!(layer.filters ?? []).isEmpty || !(layer.backgroundFilters ?? []).isEmpty ? "filter" : "")
                    apart.append("\(what) \(owner(layer)) \(Int(place.minX)),\(Int(place.minY)) \(Int(place.width))x\(Int(place.height))")
                }
            }
            for sub in layer.sublayers ?? [] { walk(sub, seen) }
        }
        walk(top, true)
        // Pages drawing no ground of their own (PaneStage.backPages): clear,
        // so blended over what is under them, and painted afresh each switch.
        func pages(_ view: NSView) -> [WKWebView] { ((view as? WKWebView).map { [$0] } ?? []) + view.subviews.flatMap(pages) }
        let webs = window.contentView.map(pages) ?? []
        let clearPages = webs.filter { $0.responds(to: NSSelectorFromString("_drawsBackground")) && ($0.value(forKey: "drawsBackground") as? Bool) == false }.count
        let covers = webs.reduce(0) { $0 + $1.subviews.filter { String(describing: type(of: $0)) == "FoldCover" }.count }
        return ["clearPages": clearPages, "covers": covers,
                "webPids": webs.compactMap { $0.responds(to: NSSelectorFromString("_webProcessIdentifier")) ? ($0.value(forKey: "_webProcessIdentifier") as? Int) : nil },
                "layers": total, "shown": shown, "masks": masks, "shadows": shadows, "filters": filters,
                "roundedClips": rounded, "outside": outside, "big": big, "clearBig": clearBig, "kinds": kinds, "apart": apart]
    }
}
