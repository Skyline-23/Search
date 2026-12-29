import Combine
import EventKit
import SwiftUI
import XCTest
@testable import Search

/// The meeting countdown on a calendar pin (#2711). The clock
/// runs only while it is on with a square to show it. Made-up events only:
/// the Mac's Calendar is never read or asked for.
final class MeetingsTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    // MARK: MeetingClock

    /// Made-up events in place of the Mac's Calendar.
    private final class Made: MeetingSource {
        var allowed = true
        func ask() async -> Bool { allowed }
        var deferred: PassthroughSubject<Meetings.Next?, Never>?
        var events: [Meetings.Event] = []
        var reads = 0
        var holdsStore = false
        func drop() { holdsStore = false }
        func next(around now: Date, skipping: Set<String>) -> AnyPublisher<Meetings.Next?, Never> {
            reads += 1
            holdsStore = true
            if let deferred { return deferred.eraseToAnyPublisher() }
            return Just(Meetings.next(in: events, now: now, skipping: skipping)).eraseToAnyPublisher()
        }
        func calendars() -> AnyPublisher<[Meetings.CalendarInfo], Never> { Just([]).eraseToAnyPublisher() }
    }

    private let center = NotificationCenter()

    @MainActor
    private func clock(_ source: Made, _ prefs: Preferences) -> MeetingClock {
        MeetingClock(reader: source, center: center, workspace: NotificationCenter(), preferences: prefs, grace: 0.05)
    }

    private func made() -> Made {
        let made = Made()
        made.events = [Meetings.Event(title: "Made up", start: Date() - 60, end: Date() + 3600, allDay: false, declined: false,
                                      cancelled: false, free: false, feed: false, calendar: "work")]
        return made
    }

    @MainActor
    private func settle(_ seconds: TimeInterval = 0.1) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    @MainActor
    func testClockTurnedOffHoldsNothing() {
        let source = made()
        let prefs = isolatedPreferences()
        let clock = clock(source, prefs)
        XCTAssertFalse(source.holdsStore)
        XCTAssertFalse(clock.watching)
        XCTAssertNil(clock.next)
        prefs.showsMeetingCountdown = false
        XCTAssertFalse(source.holdsStore)
        XCTAssertFalse(clock.watching)
        XCTAssertNil(clock.next)
    }

    @MainActor
    func testReadsOnlyWithTheSettingOnAndASquareThere() async throws {
        let source = made()
        let prefs = isolatedPreferences()
        let clock = clock(source, prefs)
        let square = MeetingViewer()
        prefs.showsMeetingCountdown = true
        XCTAssertFalse(clock.watching, "on, but no calendar is pinned")
        XCTAssertEqual(source.reads, 0)
        prefs.showsMeetingCountdown = false
        clock.watch(square)
        XCTAssertFalse(clock.watching, "a calendar pin, but off")
        XCTAssertEqual(source.reads, 0)
        prefs.showsMeetingCountdown = true
        XCTAssertTrue(clock.watching)
        try await settle()
        XCTAssertEqual(clock.next?.label, "Made up, now")
    }

    @MainActor
    func testTurnedOffAfterOnLetsGoOfEverything() async throws {
        let source = made()
        let prefs = isolatedPreferences()
        let clock = clock(source, prefs)
        let square = MeetingViewer()
        clock.watch(square)
        prefs.showsMeetingCountdown = true
        try await settle()
        XCTAssertNotNil(clock.next)
        XCTAssertTrue(source.holdsStore)
        prefs.showsMeetingCountdown = false
        XCTAssertFalse(clock.watching)
        XCTAssertFalse(source.holdsStore)
        XCTAssertNil(clock.next)
        let reads = source.reads
        center.post(name: .EKEventStoreChanged, object: nil)
        try await settle(1.2)
        XCTAssertEqual(source.reads, reads, "nothing is heard while off")
    }

    @MainActor
    func testTheLastSquareGoneStopsIt() async throws {
        let source = made()
        let prefs = isolatedPreferences()
        let clock = clock(source, prefs)
        let first = MeetingViewer(), second = MeetingViewer()
        clock.watch(first)
        clock.watch(second)
        prefs.showsMeetingCountdown = true
        clock.leave(first)
        try await settle()
        XCTAssertTrue(clock.watching, "one is still there")
        clock.leave(second)
        clock.watch(first)
        try await settle()
        XCTAssertTrue(clock.watching, "a square made again at once keeps it going")
        clock.leave(first)
        try await settle()
        XCTAssertFalse(clock.watching)
        XCTAssertFalse(source.holdsStore)
        XCTAssertNil(clock.next)
    }

    @MainActor
    func testABurstOfChangesIsOneRead() async throws {
        let source = made()
        let prefs = isolatedPreferences()
        let clock = clock(source, prefs)
        let square = MeetingViewer()
        clock.watch(square)
        prefs.showsMeetingCountdown = true
        try await settle()
        let before = source.reads
        for _ in 0..<20 { center.post(name: .EKEventStoreChanged, object: nil) }
        try await settle(1.3)
        // One for the burst; a minute turning meanwhile may add its own.
        XCTAssertGreaterThan(source.reads, before)
        XCTAssertLessThanOrEqual(source.reads, before + 2)
        withExtendedLifetime(square) {}
    }

    /// The badge itself says it is there, and that it went.
    @MainActor
    func testTheBadgeRunsTheClockWhileItIsDrawn() async throws {
        let source = made()
        let prefs = isolatedPreferences()
        let clock = clock(source, prefs)
        prefs.showsMeetingCountdown = true
        let host = NSHostingView(rootView: AnyView(Color.clear.frame(width: 34, height: 34)
            .modifier(MeetingBadge(clock: clock, fits: true, unread: nil, icon: 16, ring: nil))))
        host.frame = NSRect(x: 0, y: 0, width: 34, height: 34)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await settle(0.3)
        XCTAssertTrue(clock.watching)
        host.rootView = AnyView(Color.clear)
        host.layoutSubtreeIfNeeded()
        try await settle(0.3)
        XCTAssertFalse(clock.watching)
    }

    @MainActor
    func testAReadFromThePreviousFilterCannotReplaceTheCurrentBadge() async {
        let source = made()
        let prefs = isolatedPreferences()
        let clock = clock(source, prefs)
        let square = MeetingViewer()
        defer { clock.leave(square) }
        let old = PassthroughSubject<Meetings.Next?, Never>()
        source.deferred = old
        clock.watch(square)
        prefs.showsMeetingCountdown = true
        let current = PassthroughSubject<Meetings.Next?, Never>()
        source.deferred = current
        prefs.skippedMeetingCalendars = ["family"]
        XCTAssertEqual(source.reads, 2)
        let changes = expectation(description: "Only the new reading should be published")
        let observation = clock.$next.dropFirst().sink { next in
            XCTAssertEqual(next?.label, "Made up, now")
            changes.fulfill()
        }
        current.send(Meetings.next(in: source.events, now: Date()))
        old.send(nil)
        await fulfillment(of: [changes], timeout: 3)
        await Task.yield()
        XCTAssertEqual(clock.next?.label, "Made up, now")
        observation.cancel()
    }

    @MainActor
    func testIndependentClocksFollowOnlyTheirOwnApps() async throws {
        let first = made(), second = made()
        let a = isolatedWindows { $0.tools.meetings = clock(first, $0.preferences) }
        let b = isolatedWindows { $0.tools.meetings = clock(second, $0.preferences) }
        let one = a.makeWindow(record: WindowRecord())
        let two = b.makeWindow(record: WindowRecord())
        defer { one.closeAll(); two.closeAll() }
        let square = MeetingViewer()
        let other = MeetingViewer()
        let mine = one.windowTools.meetings
        let theirs = two.windowTools.meetings
        mine.watch(square)
        theirs.watch(other)
        defer { mine.leave(square); theirs.leave(other) }
        a.preferences.showsMeetingCountdown = true
        XCTAssertTrue(mine.watching)
        XCTAssertFalse(theirs.watching)
        XCTAssertEqual(second.reads, 0)
        b.preferences.skippedMeetingCalendars = ["work"]
        b.preferences.showsMeetingCountdown = true
        try await settle()
        XCTAssertEqual(mine.next?.label, "Made up, now")
        XCTAssertTrue(theirs.watching)
        XCTAssertNil(theirs.next)
        a.preferences.showsMeetingCountdown = false
        XCTAssertFalse(first.holdsStore)
        XCTAssertTrue(second.holdsStore)
        XCTAssertTrue(theirs.watching)
    }

    // MARK: Where the choice goes

    /// Neither another Mac nor a settings file can turn it on.
    @MainActor
    func testTheChoiceStaysOnThisMac() throws {
        let source = made()
        let prefs = isolatedPreferences()
        let clock = clock(source, prefs)
        XCTAssertFalse(prefs.showsMeetingCountdown, "off unless turned on")
        prefs.skippedMeetingCalendars = ["made-up-calendar"]
        prefs.showsMeetingCountdown = true
        XCTAssertFalse(clock.watching, "no square, nothing runs")
        XCTAssertFalse(source.holdsStore)
        XCTAssertFalse(SyncSettings.known.contains { $0.hasPrefix("pins.meetings") })
        XCTAssertFalse(SyncSettings.items(prefs).keys.contains { $0.contains("meetings") })
        let layout = String(decoding: try JSONEncoder().encode(SettingsTransfer.Layout.capture(prefs)), as: UTF8.self)
        XCTAssertFalse(layout.localizedCaseInsensitiveContains("meeting"))
        XCTAssertFalse(layout.contains("made-up-calendar"))
        prefs.showsMeetingCountdown = false
    }
}
