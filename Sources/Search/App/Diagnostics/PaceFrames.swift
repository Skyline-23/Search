import AppKit
import QuartzCore
import Combine

/// The AppKit hook is installed once in a hidden probe process. It never
/// captures a window, and a simultaneous zoom in another slot counts there.
@MainActor
final class SlotFittingProbe {
    private(set) var count = 0

    init(slot: WindowSlot) {
        _ = Self.observeFits
        slot.fittingProbe = self
    }

    private static let observeFits: Void = {
        let pick = NSSelectorFromString("systemLayoutSizeFittingSize:withHorizontalFittingPriority:verticalFittingPriority:")
        guard let method = class_getInstanceMethod(NSView.self, pick) else { return }
        typealias Fit = @convention(c) (AnyObject, Selector, NSSize, Swift.Float, Swift.Float) -> NSSize
        let original = unsafeBitCast(method_getImplementation(method), to: Fit.self)
        let block: @convention(block) (AnyObject, NSSize, Swift.Float, Swift.Float) -> NSSize = { view, size, wide, tall in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    if let view = view as? NSView {
                        for case let slot as WindowSlot in view.subviews { slot.fittingProbe?.count += 1 }
                    }
                }
            }
            return original(view, pick, size, wide, tall)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }()
}

/// A space swipe or a column scroll in a window that is drawn but never
/// seen (FoldFrames.stage), every display frame timed (Bench "paceframes",
/// idea 1051). Test runs only, in a probe started hidden.
///
/// "swipe": two fingers across the column, `steps` moves of `dx` in all, one
/// every `every` seconds, let go, and `tail` seconds more for the space to
/// be taken. "scroll": a trackpad stroke of `steps` moves of `dy` and its
/// `glide`, or with `wheel` a mouse's notches, the column's clip view moved
/// as a scroll moves it (or, with `clip` false, the events sent to the view
/// under the pointer). Answered: the gaps between display frames (late:
/// over 13 ms), each main run loop pass (busyMs, longestPass), the CPU
/// used, the rows built and where the column's scroll went.
@MainActor
enum PaceFrames {
    static func measure(_ browser: Browser, _ request: [String: Any]) async throws -> [String: Any] {
        guard NSApp.isHidden else { return ["error": "needs a hidden probe"] }
        guard let window = browser.window else { return ["error": "no window"] }
        if request["stage"] as? Bool ?? true, !FoldFrames.stage(window) { return ["error": "not staged"] }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return ["error": "no screen"] }
        let kind = request["kind"] as? String ?? "swipe"
        let dx = request["dx"] as? Double ?? -240
        let steps = request["steps"] as? Int ?? 20
        let every = request["every"] as? Double ?? 1.0 / 120
        let tail = request["tail"] as? Double ?? 0.6
        guard (1...10000).contains(steps), every >= 0, tail >= 0 else { return ["error": "invalid steps or delay"] }
        try await Task.sleep(for: .seconds(0.4))
        let sampling = DisplaySampling()
        var timestamps: [CFTimeInterval] = []
        var offsets: [Double] = []
        var hitNames: [String] = []
        let frames = sampling.timestamps.sink { time in
            timestamps.append(time)
            offsets.append(Bench.columnOffset(browser) ?? .nan)
        }
        // A 60 Hz display can still give 16.7 ms gaps. Report the actual pace.
        let observation = sampling.start(on: screen, minimum: 80)
        defer {
            frames.cancel()
            observation.cancel()
        }
        browser.draws.bodies = [:]
        let from = browser.spaceID
        let cpu0 = cpu()
        let started = CACurrentMediaTime()
        var stepMs: [Double] = []
        var fittings: SlotFittingProbe?
        if kind == "zoom" {
            // The window grown to `to` (width, height), its top left
            // kept, a step each display frame easing out, as Search's
            // own way into full screen grew it before it was macOS's
            // again (FullScreenTransition): laid out and drawn at each.
            guard let slot = browser.windows.slot(of: window) else { return ["error": "no window slot"] }
            fittings = SlotFittingProbe(slot: slot)
            let start = window.frame
            let size = request["to"] as? [Double] ?? [1700, 1050]
            guard size.count == 2 else { return ["error": "zoom needs a width and height"] }
            let target = NSRect(x: start.minX, y: start.maxY - size[1], width: size[0], height: size[1])
            for n in 1...steps {
                let f = 1 - pow(1 - Double(n) / Double(steps), 2)
                func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * f).rounded() }
                let t = CFAbsoluteTimeGetCurrent()
                window.setFrame(NSRect(x: mix(start.minX, target.minX), y: mix(start.minY, target.minY),
                                       width: mix(start.width, target.width), height: mix(start.height, target.height)), display: true)
                window.contentView?.layoutSubtreeIfNeeded()
                stepMs.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                try await Task.sleep(for: .seconds(every), tolerance: .zero)
            }
        } else if kind == "swipe" {
            let swipes = browser.windows.swipes
            let t0 = CFAbsoluteTimeGetCurrent()
            swipes.start(for: browser)
            swipes.began()
            stepMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            do {
                for _ in 0..<steps {
                    let t = CFAbsoluteTimeGetCurrent()
                    _ = swipes.moved(along: dx / Double(steps))
                    stepMs.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                    try await Task.sleep(for: .seconds(every), tolerance: .zero)
                }
            } catch {
                swipes.ended(cancelled: true)
                throw error
            }
            let end = CFAbsoluteTimeGetCurrent()
            swipes.ended()
            stepMs.append((CFAbsoluteTimeGetCurrent() - end) * 1000)
        } else {
            // Two fingers down the column, as a trackpad sends them, then their glide.
            guard let frame = window.contentView?.superview else { return ["error": "no frame"] }
            let width = Double(browser.prefs.columnWidth)
            let point = NSPoint(x: width / 2, y: Double(window.frame.height) / 2)
            guard let hit = frame.hitTest(frame.convert(point, from: nil)) else { return ["error": "nothing under"] }
            func scrolls(in view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls) }
            let column = scrolls(in: frame).first { v in let r = v.convert(v.bounds, to: nil); return r.height > 60 && Double(r.maxX) <= width + 1 }
            let under: NSView = request["direct"] as? Bool == true ? (column ?? hit) : hit
            var hitChain: [String] = []
            var v: NSView? = hit
            while let at = v, hitChain.count < 12 { hitChain.append(String(describing: type(of: at))); v = at.superview }
            hitNames = hitChain
            let dy = request["dy"] as? Double ?? -14
            let glide = request["glide"] as? Int ?? 50
            guard (0...10000).contains(glide), Int32(exactly: dy.rounded(.towardZero)) != nil else {
                return ["error": "invalid glide or delta"]
            }
            let wheel = request["wheel"] as? Bool ?? false
            var events: [(Int64, Int64, Double)] = []
            if wheel {
                events = (0..<steps).map { _ in (0, 0, dy) }
            } else {
                events.append((128, 0, 0)); events.append((1, 0, dy))
                for _ in 0..<steps { events.append((2, 0, dy)) }
                events.append((4, 0, 0))
                for g in 0..<glide { events.append((0, g == 0 ? 1 : (g == glide - 1 ? 3 : 2), dy * pow(0.95, Double(g)))) }
            }
            let clip = request["clip"] as? Bool ?? true
            for (phase, momentum, y) in events {
                let t = CFAbsoluteTimeGetCurrent()
                if clip, let column {
                    // The clip view moved as a scroll moves it: what the rows see is the same.
                    let b = column.contentView.bounds
                    let top = max(0, (column.documentView?.frame.height ?? 0) - b.height)
                    column.contentView.scroll(to: NSPoint(x: b.minX, y: min(top, max(0, b.minY - y))))
                    column.reflectScrolledClipView(column.contentView)
                } else if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(y), wheel2: 0, wheel3: 0) {
                    cg.location = CGPoint(x: window.frame.minX + point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - (window.frame.minY + point.y))
                    if !wheel {
                        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
                    }
                    if let event = NSEvent(cgEvent: cg) { under.scrollWheel(with: event) }
                }
                stepMs.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                try await Task.sleep(for: .seconds(every), tolerance: .zero)
            }
        }
        try await Task.sleep(for: .seconds(tail), tolerance: .zero)
        observation.cancel()
        let cpu1 = cpu()
        let passes = sampling.passes
        let ticks = timestamps.filter { $0 >= started - 0.001 }
        let gaps = zip(ticks, ticks.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
        func pct(_ xs: [Double], _ p: Double) -> Double {
            xs.isEmpty ? 0 : (xs[min(xs.count - 1, Int(Double(xs.count - 1) * p + 0.5))] * 10).rounded() / 10
        }
        let s = stepMs.sorted()
        let offs = offsets.filter { !$0.isNaN }
        return ["kind": kind, "ticks": ticks.count, "gapP95": pct(gaps, 0.95), "gapMax": pct(gaps, 1),
                "gapMedian": pct(gaps, 0.5), "late": gaps.filter { $0 > 13 }.count,
                "hz": window.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 0,
                "stepMedianMs": pct(s, 0.5), "stepP95Ms": pct(s, 0.95), "stepMaxMs": pct(s, 1),
                "busyMs": (passes.reduce(0, +) * 10).rounded() / 10, "longestPass": pct(passes.sorted(), 1),
                "cpuMs": ((cpu1 - cpu0) * 10000).rounded() / 10, "rows": browser.draws.bodies["row", default: 0],
                "landed": browser.spaceID != from, "tabs": browser.tabs.count,
                "offsetFrom": offs.first ?? -1, "hit": hitNames, "bodies": browser.draws.bodies, "slotMeasured": fittings?.count ?? 0,
                "size": [Double(window.frame.width), Double(window.frame.height)], "offsetTo": offs.last ?? -1]
    }

    private static func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let t = { (v: timeval) in Double(v.tv_sec) + Double(v.tv_usec) / 1e6 }
        return t(usage.ru_utime) + t(usage.ru_stime)
    }
}
