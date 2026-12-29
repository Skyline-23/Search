import Combine
import Foundation
import TabPolicy
import WebKit

// A limit on the memory open pages hold together (#998).
//
// Sleep goes by the clock (see Sleep.swift), and the clock bounds nothing:
// a morning of heavy pages, or a space of pins, which never sleep while it is
// on screen, grew until macOS slowed everything down. With Settings › Tabs ›
// Limit memory of open pages on, Search looks once a minute at what its pages
// hold, over every window, and past the limit puts the tab used longest ago
// to sleep, then the next, until the others fit.
//
// It is one look for the whole app, not one a window, since the memory is one.
// What stays awake is what stays awake for Put to Sleep by hand: what is on
// screen in any window, sound, calls, downloads, anything typed, sites chosen
// to stay awake, pins whose site may notify. And a tab used in the last five
// minutes, so going back and forth never waits for a page. So this is no hard
// cap: a page on screen can hold more than the limit by itself.
//
// Pages can share a process, a link's with the page it was opened from, and
// macOS gets nothing back until the last of them goes. So it is processes
// that are counted and let go, whole or not at all.
//
// Counted by the page each tab shows. A tab gone on to another site can keep
// the page before it in a process of its own, for Back, and WebKit doesn't
// say which: that one isn't counted until its tab sleeps, and then both go.

typealias PageLimit = TabPolicy.PageLimit

extension PageLimit {
    nonisolated static let key = "tabs.sleep.limit"

    var title: String {
        switch self {
        case .off: return "Off"
        case .quarter: return "A quarter of this Mac\u{2019}s memory"
        case .half: return "Half of this Mac\u{2019}s memory"
        }
    }

    nonisolated static func chosen(in store: UserDefaults) -> PageLimit {
        store.string(forKey: key).flatMap(PageLimit.init) ?? .off
    }
}

/// Only process identifiers cross the isolation boundary. Retaining the
/// views during sampling would keep a page alive after its tab closed.
protocol PageMeasuring: Sendable {
    func footprints(_ ids: Set<pid_t>) async -> [pid_t: UInt64]
    func waitForExit(_ id: pid_t) async
}

actor ProcessFootprints: PageMeasuring {
    func footprints(_ ids: Set<pid_t>) -> [pid_t: UInt64] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, WebProcess.usage($0)?.ri_phys_footprint ?? 0) })
    }

    func waitForExit(_ id: pid_t) async {
        // WebKit may still hold the view for two seconds (Web.heldGrace).
        // Counting it twice could send an extra tab to sleep.
        for _ in 0..<30 {
            guard !Task.isCancelled, WebProcess.usage(id) != nil else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}

struct PageMemoryInput {
    let ticks: AnyPublisher<Void, Never>
    let meter: any PageMeasuring
}

/// One subscription per application, regardless of window count.
@MainActor
final class PageMemory {
    private weak var windows: Browsers?
    private let prefs: Preferences
    private let views: NSHashTable<PageView>
    private let meter: any PageMeasuring
    private var clock: AnyCancellable?
    private var looking = false

    init(windows: Browsers, prefs: Preferences, views: NSHashTable<PageView>, input: PageMemoryInput) {
        self.windows = windows
        self.prefs = prefs
        self.views = views
        meter = input.meter
        clock = prefs.$pageLimit
            .map { $0 != .off }
            .removeDuplicates()
            .map { [ticks = input.ticks] enabled in
                enabled ? ticks : Empty<Void, Never>().eraseToAnyPublisher()
            }
            .switchToLatest()
            .sink { [weak self] in
                Task { @MainActor [weak self] in await self?.look() }
            }
    }

    /// The bench and tests can specify a smaller limit in megabytes.
    var allowed: UInt64? {
        guard prefs.sleepsTabs, let share = prefs.pageLimit.bytes(of: ProcessInfo.processInfo.physicalMemory) else { return nil }
        let set = prefs.store.integer(forKey: "sleep.limit")
        return set > 0 ? UInt64(set) << 20 : share
    }

    /// After each sleep, measure again. A protected process is tried
    /// once per pass even when it alone accounts for the entire budget.
    @discardableResult
    func look() async -> Bool {
        guard !looking else { return false }
        looking = true
        defer { looking = false }
        var tried: Set<pid_t> = []
        while !Task.isCancelled, allowed != nil {
            let ids = Set(views.allObjects.compactMap(WebProcess.id))
            guard !ids.isEmpty else { break }
            let sizes = await meter.footprints(ids)
            // The app can close windows or change settings during a sample.
            // Skip the tab walk entirely in the usual, under-budget case.
            guard !Task.isCancelled, let allowed, PageLimit.exceeds(sizes.values, limit: allowed),
                  let pid = PageLimit.next(open(sizes), over: allowed, tried: tried) else { break }
            tried.insert(pid)
            guard await sleep(pid) else { continue }
            await meter.waitForExit(pid)
        }
        return true
    }

    /// Every page view open, small windows' and peeks' too. Only a tab of a
    /// window's rows may sleep; what isn't one keeps its process.
    private func open(_ sizes: [pid_t: UInt64]) -> [PageLimit.Page] {
        let tabs = self.tabs
        return views.allObjects.compactMap { web in
            guard let pid = WebProcess.id(of: web), let bytes = sizes[pid] else { return nil }
            guard let (browser, tab) = tabs[ObjectIdentifier(web)] else {
                return PageLimit.Page(pid: pid, bytes: bytes, touched: .distantFuture, kept: true)
            }
            return PageLimit.Page(pid: pid, bytes: bytes, touched: tab.touched, kept: browser.awake(because: tab, byHand: true) != nil)
        }
    }

    /// The tabs holding a page, in every window and space, by its view. Not a
    /// pop-up window's: those never slept on their own.
    private var tabs: [ObjectIdentifier: (browser: Browser, tab: Tab)] {
        var found: [ObjectIdentifier: (browser: Browser, tab: Tab)] = [:]
        for browser in windows?.all ?? [] where !browser.isPopup {
            for tab in browser.tabs + browser.parkedTabs {
                if let web = tab.built { found[ObjectIdentifier(web)] = (browser, tab) }
            }
        }
        return found
    }

    /// Every tab of a process put to sleep, the one used longest ago first;
    /// false as soon as one stays awake.
    private func sleep(_ pid: pid_t) async -> Bool {
        let going = tabs.values
            .filter { $0.tab.built.flatMap(WebProcess.id) == pid }
            .sorted { $0.tab.touched < $1.tab.touched }
        // Something typed in one keeps them all, so that is asked before the
        // first goes: asleep beside it, the others would have freed nothing.
        if going.count > 1 {
            for (browser, tab) in going where !browser.savesByItself(tab) {
                guard await answer(tab.unsaved()) == false else { return false }
            }
        }
        for (browser, tab) in going {
            // Looked at since it was chosen: not left long enough any more.
            guard !Task.isCancelled, allowed != nil,
                  tab.built.flatMap(WebProcess.id) == pid,
                  Date().timeIntervalSince(tab.touched) >= PageLimit.recent else { return false }
            // Longer than for a question: given up on too soon, a slow page
            // still slept once it answered, and by then the next one had too.
            _ = await answer(browser.sleep(tab, byHand: true, quiet: true), within: 15)
            // The tab rather than the answer: the clock may have been putting
            // it to sleep already, and then the answer says something else.
            guard tab.asleep else { return false }
        }
        return true
    }

    /// Take the first result, or nil if the page exceeds its deadline,
    /// so one that never answers doesn't hold up the rest for good.
    private func answer<P: Publisher>(_ result: P, within seconds: TimeInterval = 3) async -> P.Output?
        where P.Failure == Never {
        for await value in result.timeout(.seconds(seconds), scheduler: DispatchQueue.main).values {
            return value
        }
        return nil
    }
}
