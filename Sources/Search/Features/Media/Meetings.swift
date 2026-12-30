import AppKit
import Combine
import EventKit
import TabPolicy

// The next meeting on a pinned calendar site's square, as Arc's favourites
// did: "5m" in the last 15 minutes before it, "now" while it runs (#2711).
// Off unless turned on in Settings › Spaces & Pins, which is when macOS asks
// whether Search may read Calendars.
//
// The events come from the Mac's Calendar, which already holds the Google,
// Exchange and iCloud accounts, never from the calendar page itself. They
// are read only to draw that badge: the next one is held in memory while
// Search runs, and nothing of them is stored or sent anywhere.

typealias Meetings = PinnedMeeting

extension PinnedMeeting {
    /// One of the Mac's calendars, for choosing which count: its colour as
    /// sRGB parts, so the list draws the dot Calendar does.
    struct CalendarInfo: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let account: String
        let red: Double
        let green: Double
        let blue: Double
    }

    /// Whether `tab` is a pin a meeting may be said on: the setting on, a
    /// calendar site, and nothing private about the tab or its window.
    @MainActor static func shows(on tab: Tab, in browser: Browser) -> Bool {
        browser.prefs.showsMeetingCountdown && !browser.privateWindow && !tab.shy && isCalendar(tab.home)
    }
}

/// Where the clock reads from: the Mac's Calendar, or a test's made-up events.
@MainActor
protocol MeetingSource: AnyObject {
    var allowed: Bool { get }
    func ask() async -> Bool
    func drop()
    func next(around now: Date, skipping: Set<String>) -> AnyPublisher<Meetings.Next?, Never>
    func calendars() -> AnyPublisher<[Meetings.CalendarInfo], Never>
}

/// One calendar square on screen (MeetingBadge). The clock keeps these
/// weakly, so one that goes without saying so doesn't hold it running.
@MainActor
final class MeetingViewer {
    nonisolated init() {}
}

/// Keeps `next` current while the setting is on and a calendar square is
/// there to show it: on a minute's tick, when
/// Calendar's events change, after the Mac wakes or its clock is set, and
/// when Search comes forward (access may have been granted in System
/// Settings meanwhile).
@MainActor
final class MeetingClock: ObservableObject {
    @Published private(set) var next: Meetings.Next?

    /// The calendars left out (Settings › Choose…); every other one counts,
    /// one added later too.
    private var skipped: Set<String> = [] {
        didSet { if on && skipped != oldValue { refresh() } }
    }

    private let reader: any MeetingSource
    /// How long after the last square goes the clock stops: a change of
    /// space takes the squares away and makes them again.
    private let grace: TimeInterval
    /// The setting.
    private var enabled = false
    /// Running: the setting on, and a square to show it.
    private var on = false
    private let viewers = NSHashTable<MeetingViewer>.weakObjects()
    private let center: NotificationCenter
    private let workspace: NotificationCenter
    private var preferences = Set<AnyCancellable>()
    private var watches = Set<AnyCancellable>()
    private var reading: AnyCancellable?
    private var tick: Timer?
    private var departure: AnyCancellable?

    /// Following two switches creates no EventKit store. Calendar events
    /// are observed only while a pin is visible and its switch is on.
    init(reader: any MeetingSource, center: NotificationCenter, workspace: NotificationCenter,
         preferences: Preferences, grace: TimeInterval = 1) {
        self.reader = reader
        self.center = center
        self.workspace = workspace
        self.grace = grace
        preferences.$skippedMeetingCalendars.map { Set($0) }.removeDuplicates()
            .sink { [weak self] in self?.skipped = $0 }.store(in: &self.preferences)
        preferences.$showsMeetingCountdown.removeDuplicates()
            .sink { [weak self] in self?.run($0) }.store(in: &self.preferences)
    }

    isolated deinit { tick?.invalidate() }

    var allowed: Bool { reader.allowed }
    func ask() async -> Bool { await reader.ask() }

    /// The setting turned on or off.
    private func run(_ enabled: Bool) {
        self.enabled = enabled
        settleOn()
    }

    /// A calendar square came.
    func watch(_ viewer: MeetingViewer) {
        departure = nil
        viewers.add(viewer)
        settleOn()
    }

    /// A calendar square went.
    func leave(_ viewer: MeetingViewer) {
        viewers.remove(viewer)
        guard on, viewers.allObjects.isEmpty else { return }
        departure = Just(()).delay(for: .seconds(grace), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.settleOn() }
    }

    /// Starts or stops, whichever the setting and the squares ask for.
    private func settleOn() {
        let wanted = enabled && !viewers.allObjects.isEmpty
        guard wanted != on else { return }
        on = wanted
        guard wanted else {
            stop()
            reader.drop()
            if next != nil { next = nil }
            return
        }
        center.publisher(for: .EKEventStoreChanged)
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &watches)
        workspace.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: center.publisher(for: .NSSystemClockDidChange))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.restart() }.store(in: &watches)
        center.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &watches)
        restart()
    }

    /// The picker never asks for access. Only the explicit switch may do so.
    func calendars() async -> [Meetings.CalendarInfo] {
        guard reader.allowed else { return [] }
        for await calendars in reader.calendars().values { return calendars }
        return []
    }

    var watching: Bool { !watches.isEmpty || tick != nil }

    private func stop() {
        departure = nil
        reading = nil
        watches.removeAll()
        tick?.invalidate()
        tick = nil
    }

    /// Reads now, and ticks on each minute from here: a countdown that
    /// changes half a minute late reads wrong. Again after a wake or a new
    /// clock, when the old tick no longer falls on the minute.
    private func restart() {
        tick?.invalidate()
        let now = Date()
        // Just past the minute, so a meeting starting on it already reads "now".
        let first = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60.5)
        let timer = Timer(fire: first, interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
        refresh()
    }

    private func refresh() {
        // A square gone without a word (its window closed) stops it here.
        settleOn()
        guard on else { return }
        // Replacing the subscription also rejects a late result from a
        // previous minute, an old filter or a pin that has since gone.
        reading = reader.next(around: Date(), skipping: skipped)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                guard let self, self.on, self.next != next else { return }
                self.next = next
            }
    }
}
