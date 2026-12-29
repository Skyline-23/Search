import Combine
import AppKit
import WebKit

/// A request can become obsolete while it waits. Only the queue supplies
/// the page, so a pending request need not keep a closed view alive.
@MainActor
protocol PageLoad {
    @discardableResult
    func begin(in view: PageView) -> Bool
}

// Pages out of sight load a few at a time.
//
// A page loading runs its scripts on a processor of its own, and twenty tabs
// reloaded at once, or a run of links opened behind the one you read, had
// twenty pages each wanting a whole processor: more than a Mac has. The
// window's own thread then waited its turn with them, ready but not running
// — a step of 35 ms of work took 280 ms to come round, and a swipe between
// spaces stopped for up to 700 ms (Bench "passes", Tests/tabs_loading.py).
// Six at once on twelve processors left it nothing to wait for.
//
// So a page out of sight starts loading only while fewer than `at` others
// out of sight are; the rest wait, in the order they were asked for. A page
// in sight never waits, and one that comes into sight while waiting starts
// at once (PageView.viewDidMoveToWindow). A page's turn ends as it stops
// loading, or two seconds on if it never started, or twenty seconds on
// whatever it is doing: a page that never says it is done doesn't hold up
// the rest for good.

@MainActor
final class LoadTurns {
    private let settings: UserDefaults

    init(settings: UserDefaults) { self.settings = settings }

    /// How many pages out of sight load at once: half the Mac's processors,
    /// from two to eight; or `load.turns`, for the bench and the measurements.
    var at: Int {
        let set = settings.integer(forKey: "load.turns")
        return set > 0 ? set : min(8, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    private final class Turn {
        weak var view: PageView?
        var started = false
        var observers = Set<AnyCancellable>()
        init(_ view: PageView) { self.view = view }
    }

    private struct Waiting {
        weak var view: PageView?
        let load: any PageLoad
    }

    private var turns: [ObjectIdentifier: Turn] = [:]
    private var waiting: [Waiting] = []
    private var draining = false

    /// How many pages out of sight are loading in their turn, and waiting
    /// for one, for the bench.
    var loadingCount: Int { turns.count }
    var waitingCount: Int { waiting.count }

    /// In a window that shows: not out of every window, nor in the room off
    /// every screen where a script's or an agent's tabs are laid out
    /// (PageRoom).
    static func inSight(_ view: PageView) -> Bool {
        guard let window = view.window else { return false }
        return window !== PageRoom.shared.window
    }

    /// `load` for `view`: now, if the view is in sight or a turn is free;
    /// otherwise once one is. A load asked for again replaces the one
    /// waiting.
    func start(_ view: PageView, _ load: any PageLoad) {
        waiting.removeAll { $0.view == nil || $0.view === view }
        finish(ObjectIdentifier(view), next: false)
        if Self.inSight(view) {
            load.begin(in: view)
        } else if turns.count < at {
            run(view, load)
        } else {
            waiting.append(Waiting(view: view, load: load))
        }
        next()
    }

    /// The view came into sight: what it waits for, now, and the turn it
    /// held given to another.
    func shown(_ view: PageView) {
        finish(ObjectIdentifier(view))
        guard let index = waiting.firstIndex(where: { $0.view === view }) else { return }
        let load = waiting.remove(at: index).load
        load.begin(in: view)
    }

    /// A page that leaves this application must not start an old queued load.
    func remove(_ view: PageView) {
        waiting.removeAll { $0.view == nil || $0.view === view }
        finish(ObjectIdentifier(view))
    }

    private func run(_ view: PageView, _ load: any PageLoad) {
        let id = ObjectIdentifier(view)
        let turn = Turn(view)
        turns[id] = turn
        view.publisher(for: \.isLoading, options: [.new])
            .sink { [weak self, weak turn] loading in
                guard let self, let turn, turns[id] === turn else { return }
                if loading { turn.started = true } else if turn.started { finish(id) }
            }
            .store(in: &turn.observers)
        // The short limit covers requests that never start. Once the
        // page starts, only the hard limit can give its slot back early.
        for (after, onlyIfIdle) in [(2, true), (20, false)] {
            Just(()).delay(for: .seconds(after), scheduler: DispatchQueue.main)
                .sink { [weak self, weak turn] in
                    guard let self, let turn, turns[id] === turn, !(onlyIfIdle && turn.started) else { return }
                    finish(id)
                }
                .store(in: &turn.observers)
        }
        let began = load.begin(in: view)
        // Opening a page can synchronously replace the request. A stale
        // return must not release the slot belonging to the replacement.
        guard turns[id] === turn else { return }
        if !began { finish(id) } else if view.isLoading { turn.started = true }
    }

    private func finish(_ id: ObjectIdentifier, next more: Bool = true) {
        guard let turn = turns.removeValue(forKey: id) else { return }
        turn.observers.removeAll()
        if more { next() }
    }

    private func next() {
        // A stale load can finish synchronously. Drain it in this loop
        // instead of recursively entering the next waiting page.
        guard !draining else { return }
        draining = true
        defer { draining = false }
        // Views gone since they took their turn give it back.
        for (id, turn) in turns where turn.view == nil { finish(id, next: false) }
        while turns.count < at, !waiting.isEmpty {
            let first = waiting.removeFirst()
            guard let view = first.view else { continue }
            if Self.inSight(view) {
                first.load.begin(in: view)
            } else {
                run(view, first.load)
            }
        }
    }
}
