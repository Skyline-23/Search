import Combine
import XCTest
@testable import ExtensionEvents

/// What the browser keeps for extensions that listen for tab groups or for
/// idleness: nothing at all while none does, and one
/// word on a port, not a reading for each, when something changes.
@MainActor
final class ExtensionWatchTests: XCTestCase {
    /// A context to speak to, and what it was told.
    @MainActor private final class Port: ExtensionEventPort {
        let input = PassthroughSubject<Any, Error>()
        var messages: AnyPublisher<Any, Error> { input.eraseToAnyPublisher() }
        var told: [[String: Any]] = []
        var isDisconnected = false
        var disconnectOnReply = false
        var stops = 0

        func deliver(_ event: [String: Any]) {
            told.append(event)
            if disconnectOnReply { input.send(completion: .finished) }
        }

        func stopListening() {
            stops += 1
            isDisconnected = true
            input.send(completion: .finished)
        }
    }

    @MainActor private final class Context {
        let port = Port()
        var told: [[String: Any]] { port.told }
        var alive: Bool {
            get { !port.isDisconnected }
            set { port.isDisconnected = !newValue }
        }
        lazy var ear = ExtensionEar(extensionID: "test", port: port)
    }

    func testHandshakeStartsOnlyOnListenAndReplaysStateWithoutAddingATimer() {
        let source = Idle(), port = Port()
        source.reading = .init(locked: false, quiet: 20)
        let listeners = ExtensionListeners(activity: source)
        listeners.connect(port, extensionID: "a", feed: .idle)
        port.input.send(["listen": false])
        port.input.send("invalid")
        XCTAssertEqual(port.told.count, 1)
        XCTAssertEqual(port.told.first?["ready"] as? Bool, true)
        XCTAssertEqual(source.observing, 0)
        for _ in 0..<2 { port.input.send(["listen": true, "every": 1] as [String: Any]) }
        XCTAssertEqual(port.told.compactMap { $0["listening"] as? Bool }, [true, true])
        XCTAssertEqual(port.told.compactMap { $0["state"] as? String }, ["idle", "idle"])
        XCTAssertEqual(source.observing, 1)
        XCTAssertEqual(source.pending.map(\.delay), [15])
        port.input.send(["listen": true, "every": Double.infinity] as [String: Any])
        XCTAssertEqual(source.pending.map(\.delay), [41])
        port.input.send(completion: .finished)
        XCTAssertEqual(port.stops, 1)
        XCTAssertTrue(source.pending.isEmpty)
        XCTAssertEqual(source.stoppedObserving, 1)
    }

    func testRestartDropsOnlyTheWorkerInThatProfile() {
        let source = Idle(), groups = Groups(), other = Groups()
        let worker = Port(), popup = Port(), separate = Port()
        let listeners = ExtensionListeners(activity: source)
        listeners.connect(worker, extensionID: "a", feed: .groups(groups.watch))
        listeners.connect(popup, extensionID: "a", feed: .idle)
        listeners.connect(separate, extensionID: "b", feed: .groups(other.watch))
        worker.input.send(["listen": true, "worker": true])
        popup.input.send(["listen": true])
        separate.input.send(["listen": true, "worker": true])
        XCTAssertTrue(groups.watch.isListened)
        listeners.workerGone(of: "a")
        XCTAssertEqual(worker.stops, 1)
        XCTAssertFalse(groups.watch.isListened)
        XCTAssertTrue(other.watch.isListened)
        XCTAssertTrue(listeners.idle.isRunning)
        XCTAssertEqual(listeners.status(in: groups.watch)["ports"] as? Int, 2)
        XCTAssertEqual(popup.stops + separate.stops, 0)
    }

    func testDisconnectDuringTheReplyDoesNotReviveASubscription() {
        let source = Idle(), port = Port(), groups = Groups()
        let listeners = ExtensionListeners(activity: source)
        listeners.connect(port, extensionID: "a", feed: .idle)
        port.disconnectOnReply = true
        port.input.send(["listen": true])
        XCTAssertEqual(port.stops, 1)
        XCTAssertEqual(source.observing, 0)
        XCTAssertEqual(listeners.status(in: groups.watch)["ports"] as? Int, 0)
    }

    func testSilentDisconnectIsSweptAndErrorsCloseTheNewListener() {
        let source = Idle(), groups = Groups(), old = Port(), next = Port()
        let listeners = ExtensionListeners(activity: source)
        listeners.connect(old, extensionID: "a", feed: .idle)
        old.input.send(["listen": true])
        old.isDisconnected = true
        listeners.connect(next, extensionID: "a", feed: .groups(groups.watch))
        XCTAssertEqual(source.stoppedObserving, 1)
        XCTAssertEqual(old.stops, 1)
        next.input.send(["listen": true])
        XCTAssertTrue(groups.watch.isListened)
        next.input.send(completion: .failure(CancellationError()))
        XCTAssertEqual(next.stops, 1)
        XCTAssertFalse(groups.watch.isListened)
        XCTAssertEqual(listeners.status(in: groups.watch)["ports"] as? Int, 0)
    }

    func testReleasingOneRegistryLeavesTheOtherAlone() {
        let source = Idle(), groups = Groups(), tab = Port(), idle = Port(), other = Port()
        let second = ExtensionListeners(activity: source)
        second.connect(other, extensionID: "a", feed: .idle)
        other.input.send(["listen": true])
        var first: ExtensionListeners? = ExtensionListeners(activity: source)
        weak var original: ExtensionListeners?
        original = first
        first?.connect(tab, extensionID: "a", feed: .groups(groups.watch))
        first?.connect(idle, extensionID: "a", feed: .idle)
        tab.input.send(["listen": true])
        idle.input.send(["listen": true])
        XCTAssertEqual(source.pending.count, 2)
        first = nil
        XCTAssertNil(original)
        XCTAssertFalse(groups.watch.isListened)
        XCTAssertEqual(tab.stops, 1)
        XCTAssertEqual(idle.stops, 1)
        XCTAssertEqual(source.pending.count, 1)
        XCTAssertTrue(second.idle.isRunning)
        XCTAssertEqual(other.stops, 0)
    }

    // MARK: groups

    private func shape(_ id: Int, _ name: String, collapsed: Bool = false) -> GroupWatch.Shape {
        GroupWatch.Shape(id: UUID(uuid: (UInt8(id), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), name: name, collapsed: collapsed)
    }

    @MainActor private final class Groups: ExtensionGroups {
        var now: Set<GroupWatch.Shape> = []
        var reads = 0
        var deferred = 0
        let turns = PassthroughSubject<Void, Never>()
        lazy var watch = GroupWatch(
            source: self,
            turn: turns.handleEvents(receiveSubscription: { [weak self] _ in self?.deferred += 1 })
                .eraseToAnyPublisher()
        )

        func visibleGroups() -> Set<GroupWatch.Shape> {
            reads += 1
            return now
        }

        func run() {
            deferred = 0
            turns.send()
        }
    }

    func testGroupsAreNeitherReadNorScheduledWhileNobodyListens() {
        let groups = Groups()
        for _ in 0..<5 { groups.watch.changed() }
        XCTAssertEqual(groups.reads, 0)
        XCTAssertEqual(groups.deferred, 0)
        XCTAssertFalse(groups.watch.isListened)
    }

    func testAGroupChangeIsOneWordToEachListener() {
        let groups = Groups(), first = Context(), second = Context()
        groups.now = [shape(1, "Reading")]
        groups.watch.add(first.ear)
        groups.watch.add(second.ear)
        groups.watch.add(second.ear)
        XCTAssertEqual(groups.reads, 1, "the groups as they are, once, as the first one starts to listen")

        groups.now = [shape(1, "Later"), shape(2, "Work")]
        for _ in 0..<4 { groups.watch.changed() }
        XCTAssertEqual(groups.deferred, 1, "several changes at once are one look")
        XCTAssertTrue(first.told.isEmpty, "nothing is said before the change has been made")
        groups.run()
        XCTAssertEqual(groups.reads, 2)
        XCTAssertEqual(first.told.count, 1)
        XCTAssertEqual(first.told.first?["changed"] as? Bool, true)
        XCTAssertEqual(second.told.count, 1, "listening twice is still one ear")
    }

    func testAChangeAnExtensionCannotSeeIsNotSaid() {
        let groups = Groups(), context = Context()
        groups.now = [shape(1, "Reading")]
        groups.watch.add(context.ear)
        // A tab opened or closed in a group that stays what it was.
        groups.watch.changed()
        groups.run()
        XCTAssertTrue(context.told.isEmpty)
        // Folded, which an extension sees.
        groups.now = [shape(1, "Reading", collapsed: true)]
        groups.watch.changed()
        groups.run()
        XCTAssertEqual(context.told.count, 1)
        // The same again says nothing more.
        groups.watch.changed()
        groups.run()
        XCTAssertEqual(context.told.count, 1)
    }

    func testAContextThatHasGoneIsDroppedAndTheLastOneGoingStopsTheWatch() {
        let groups = Groups(), gone = Context(), staying = Context()
        groups.watch.add(gone.ear)
        groups.watch.add(staying.ear)
        gone.alive = false
        groups.now = [shape(1, "New")]
        groups.watch.changed()
        groups.run()
        XCTAssertTrue(gone.told.isEmpty)
        XCTAssertEqual(staying.told.count, 1)
        groups.watch.remove(staying.ear)
        XCTAssertFalse(groups.watch.isListened)
        let reads = groups.reads
        groups.watch.changed()
        XCTAssertEqual(groups.deferred, 0)
        XCTAssertEqual(groups.reads, reads)
    }

    // MARK: idle

    /// A clock that never ticks by itself: what was scheduled and cancelled.
    @MainActor private final class Idle: IdleSource {
        final class Tick {
            let delay: TimeInterval
            let fire = PassthroughSubject<Void, Never>()
            var cancelled = false
            init(_ delay: TimeInterval) { self.delay = delay }
        }

        var reading = IdleWatch.Reading(locked: false, quiet: 0)
        let changes = PassthroughSubject<Void, Never>()
        var scheduled: [Tick] = []
        var observing = 0
        var stoppedObserving = 0
        var signals: AnyPublisher<Void, Never> {
            changes.handleEvents(
                receiveSubscription: { [weak self] _ in self?.observing += 1 },
                receiveCancel: { [weak self] in self?.stoppedObserving += 1 }
            ).eraseToAnyPublisher()
        }

        func tick(after delay: TimeInterval) -> AnyPublisher<Void, Never> {
            let tick = Tick(delay)
            scheduled.append(tick)
            return tick.fire.handleEvents(receiveCancel: { [weak tick] in tick?.cancelled = true })
                .eraseToAnyPublisher()
        }

        var pending: [Tick] { scheduled.filter { !$0.cancelled } }
        func tick() { pending.last?.fire.send() }
    }

    func testNothingIsScheduledOrObservedForIdlenessWhileNobodyListens() {
        let idle = Idle()
        let watch = IdleWatch(source: idle)
        XCTAssertFalse(watch.isRunning)
        XCTAssertTrue(idle.scheduled.isEmpty)
        XCTAssertEqual(idle.observing, 0)
    }

    func testIdleIsLookedForWhenItCouldBeginNotEveryFifteenSeconds() {
        let idle = Idle(), context = Context()
        let watch = IdleWatch(source: idle)
        idle.reading = .init(locked: false, quiet: 10)
        watch.add(context.ear, threshold: 60)
        XCTAssertTrue(context.told.isEmpty, "active, as the shim begins")
        XCTAssertEqual(idle.pending.count, 1, "one look, not a timer that repeats")
        XCTAssertEqual(idle.pending.first?.delay, 51, "the 50 s still to go, and a second over")
        XCTAssertEqual(idle.observing, 1)

        idle.reading = .init(locked: false, quiet: 61)
        idle.tick()
        XCTAssertEqual(context.told.map { $0["state"] as? String }, ["idle"])
        XCTAssertEqual(idle.pending.count, 1)
        XCTAssertEqual(idle.pending.first?.delay, 15, "coming back is looked for as often as it was")
    }

    func testSomeoneWhoWasActiveInTheMeantimePutsTheLookOff() {
        let idle = Idle(), context = Context()
        let watch = IdleWatch(source: idle)
        idle.reading = .init(locked: false, quiet: 10)
        watch.add(context.ear, threshold: 60)
        idle.reading = .init(locked: false, quiet: 2)
        idle.tick()
        XCTAssertTrue(context.told.isEmpty)
        XCTAssertEqual(idle.pending.first?.delay, 59)
    }

    func testLockingIsToldAtOnceAndWaitsForTheUnlock() {
        let idle = Idle(), context = Context()
        let watch = IdleWatch(source: idle)
        watch.add(context.ear, threshold: 60)
        idle.reading = .init(locked: true, quiet: 3)
        idle.changes.send()
        XCTAssertEqual(context.told.map { $0["state"] as? String }, ["locked"])
        XCTAssertEqual(idle.pending.count, 1)
        XCTAssertGreaterThanOrEqual(idle.pending.first?.delay ?? 0, 60, "no quick look while locked")
        idle.reading = .init(locked: false, quiet: 1)
        idle.changes.send()
        XCTAssertEqual(context.told.map { $0["state"] as? String }, ["locked", "active"])
    }

    func testTheNearestLookServesEveryListener() {
        let idle = Idle(), short = Context(), long = Context()
        let watch = IdleWatch(source: idle)
        idle.reading = .init(locked: false, quiet: 20)
        watch.add(long.ear, threshold: 300)
        watch.add(short.ear, threshold: 30)
        XCTAssertEqual(idle.pending.count, 1, "the earlier look is put off, not kept")
        XCTAssertEqual(idle.pending.first?.delay, 11)
        idle.reading = .init(locked: false, quiet: 31)
        idle.tick()
        XCTAssertEqual(short.told.count, 1)
        XCTAssertTrue(long.told.isEmpty)
    }

    func testTheLastListenerGoingEndsTheLooksAndTheObserving() {
        let idle = Idle(), first = Context(), second = Context()
        let watch = IdleWatch(source: idle)
        watch.add(first.ear, threshold: 60)
        watch.add(second.ear, threshold: 60)
        XCTAssertEqual(idle.observing, 1, "one observer for both")
        watch.remove(first.ear)
        XCTAssertTrue(watch.isRunning)
        watch.remove(second.ear)
        XCTAssertFalse(watch.isRunning)
        XCTAssertTrue(idle.pending.isEmpty, "nothing left scheduled")
        XCTAssertEqual(idle.stoppedObserving, 1)
    }

    func testAContextThatHasGoneEndsTheLooksAtTheNextOne() {
        let idle = Idle(), context = Context()
        let watch = IdleWatch(source: idle)
        watch.add(context.ear, threshold: 60)
        context.alive = false
        idle.tick()
        XCTAssertFalse(watch.isRunning)
        XCTAssertTrue(idle.pending.isEmpty)
    }

    func testAListenerAddedAgainIsToldWhatItMayHaveMissed() {
        let idle = Idle(), context = Context()
        let watch = IdleWatch(source: idle)
        idle.reading = .init(locked: false, quiet: 100)
        watch.add(context.ear, threshold: 60)
        XCTAssertEqual(context.told.count, 1)
        // The shim says hello again (its first may have been lost): it starts
        // from active, so idle is said once more.
        context.ear.told = "active"
        watch.add(context.ear, threshold: 60)
        XCTAssertEqual(context.told.count, 2)
        XCTAssertEqual(idle.pending.count, 1)
    }

    func testEndingAnIdleWatchCancelsPendingWorkAndNotifications() {
        let idle = Idle(), context = Context()
        var watch: IdleWatch? = IdleWatch(source: idle)
        watch?.add(context.ear, threshold: 60)
        XCTAssertEqual(idle.pending.count, 1)
        watch = nil
        idle.reading = .init(locked: true, quiet: 0)
        idle.changes.send()
        idle.scheduled.first?.fire.send()
        XCTAssertTrue(context.told.isEmpty)
        XCTAssertTrue(idle.pending.isEmpty)
        XCTAssertEqual(idle.stoppedObserving, 1)
    }

    func testStateAndWait() {
        typealias R = IdleWatch.Reading
        XCTAssertEqual(IdleWatch.state(R(locked: false, quiet: 59), threshold: 60), "active")
        XCTAssertEqual(IdleWatch.state(R(locked: false, quiet: 60), threshold: 60), "idle")
        XCTAssertEqual(IdleWatch.state(R(locked: true, quiet: 600), threshold: 60), "locked", "locked beats idle")
        XCTAssertEqual(IdleWatch.wait(after: "active", quiet: 0, threshold: 60), 61)
        XCTAssertEqual(IdleWatch.wait(after: "active", quiet: 59, threshold: 60), 2)
        XCTAssertEqual(IdleWatch.wait(after: "idle", quiet: 90, threshold: 60), 15)
    }
}
