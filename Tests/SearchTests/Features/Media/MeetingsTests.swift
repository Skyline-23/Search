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
    private final class Made: MeetingSource, @unchecked Sendable {
        var events: [Meetings.Event] = []
        var reads = 0
        var holdsStore = false
        func drop() { holdsStore = false }
        func read(around now: Date, _ done: @escaping @Sendable ([Meetings.Event]?) -> Void) {
            reads += 1
            holdsStore = true
            done(events)
        }
        func calendars(_ done: @escaping @Sendable ([Meetings.CalendarInfo]) -> Void) { done([]) }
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
        let clock = MeetingClock()
        XCTAssertFalse(clock.holdsStore)
        XCTAssertFalse(clock.watching)
        XCTAssertNil(clock.next)
        clock.run(false)
        XCTAssertFalse(clock.holdsStore)
        XCTAssertFalse(clock.watching)
        XCTAssertNil(clock.next)
    }

    @MainActor
    func testReadsOnlyWithTheSettingOnAndASquareThere() async throws {
        let source = made()
        let clock = MeetingClock(reader: source, grace: 0.05)
        let square = MeetingViewer()
        clock.run(true)
        XCTAssertFalse(clock.watching, "on, but no calendar is pinned")
        XCTAssertEqual(source.reads, 0)
        clock.run(false)
        clock.watch(square)
        XCTAssertFalse(clock.watching, "a calendar pin, but off")
        XCTAssertEqual(source.reads, 0)
        clock.run(true)
        XCTAssertTrue(clock.watching)
        try await settle()
        XCTAssertEqual(clock.next?.label, "Made up, now")
    }

    @MainActor
    func testTurnedOffAfterOnLetsGoOfEverything() async throws {
        let source = made()
        let clock = MeetingClock(reader: source, grace: 0.05)
        let square = MeetingViewer()
        clock.watch(square)
        clock.run(true)
        try await settle()
        XCTAssertNotNil(clock.next)
        XCTAssertTrue(clock.holdsStore)
        clock.run(false)
        XCTAssertFalse(clock.watching)
        XCTAssertFalse(clock.holdsStore)
        XCTAssertNil(clock.next)
        let reads = source.reads
        NotificationCenter.default.post(name: .EKEventStoreChanged, object: nil)
        try await settle(1.2)
        XCTAssertEqual(source.reads, reads, "nothing is heard while off")
    }

    @MainActor
    func testTheLastSquareGoneStopsIt() async throws {
        let source = made()
        let clock = MeetingClock(reader: source, grace: 0.05)
        let first = MeetingViewer(), second = MeetingViewer()
        clock.watch(first)
        clock.watch(second)
        clock.run(true)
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
        XCTAssertFalse(clock.holdsStore)
        XCTAssertNil(clock.next)
    }

    @MainActor
    func testABurstOfChangesIsOneRead() async throws {
        let source = made()
        let clock = MeetingClock(reader: source, grace: 0.05)
        let square = MeetingViewer()
        clock.watch(square)
        clock.run(true)
        try await settle()
        let before = source.reads
        for _ in 0..<20 { NotificationCenter.default.post(name: .EKEventStoreChanged, object: nil) }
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
        let clock = MeetingClock(reader: source, grace: 0.05)
        clock.run(true)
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

    // MARK: Where the choice goes

    /// Neither another Mac nor a settings file can turn it on.
    @MainActor
    func testTheChoiceStaysOnThisMac() throws {
        let prefs = Preferences()
        XCTAssertFalse(prefs.showsMeetingCountdown, "off unless turned on")
        defer { ["pins.meetings", "pins.meetings.skip"].forEach(Store.settings.removeObject) }
        prefs.skippedMeetingCalendars = ["made-up-calendar"]
        prefs.showsMeetingCountdown = true
        XCTAssertFalse(MeetingClock.shared.watching, "no square, nothing runs")
        XCTAssertFalse(MeetingClock.shared.holdsStore)
        XCTAssertFalse(SyncSettings.known.contains { $0.hasPrefix("pins.meetings") })
        XCTAssertFalse(SyncSettings.items(prefs).keys.contains { $0.contains("meetings") })
        let layout = String(decoding: try JSONEncoder().encode(SettingsTransfer.Layout.capture(prefs)), as: UTF8.self)
        XCTAssertFalse(layout.localizedCaseInsensitiveContains("meeting"))
        XCTAssertFalse(layout.contains("made-up-calendar"))
        prefs.showsMeetingCountdown = false
    }
}
