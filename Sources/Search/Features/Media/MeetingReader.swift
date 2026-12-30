import Combine
import CoreGraphics
import EventKit
import Foundation

/// A visible clock shares one reader. Dropping the clock ends that
/// session, even if an earlier EventKit query has not returned yet.
@MainActor
final class MeetingReader: MeetingSource {
    private var session: CalendarSession?
    var allowed: Bool { CalendarSession.allowed }

    /// Use a separate store for the prompt so the next read sees the new grant.
    func ask() async -> Bool {
        if allowed { return true }
        return await Task.detached(priority: .userInitiated) {
            (try? await EKEventStore().requestFullAccessToEvents()) ?? false
        }.value
    }

    func drop() { session = nil }

    func next(around now: Date, skipping: Set<String>) -> AnyPublisher<Meetings.Next?, Never> {
        guard allowed else {
            drop()
            return Just(nil).eraseToAnyPublisher()
        }
        let reader = session ?? CalendarSession()
        session = reader
        return Future { reply in
            Task { reply(.success(await reader.next(around: now, skipping: skipping))) }
        }.eraseToAnyPublisher()
    }

    func calendars() -> AnyPublisher<[Meetings.CalendarInfo], Never> {
        // With no clock, this read borrows a store only until it completes.
        let reader = session ?? CalendarSession()
        return Future { reply in
            Task { reply(.success(await reader.calendars())) }
        }.eraseToAnyPublisher()
    }
}

/// EventKit talks to another process. Confine its objects and all blocking
/// queries to a serial utility queue. Only the resulting values leave it.
private actor CalendarSession {
    private nonisolated let queue = DispatchSerialQueue(label: "com.officecommun.search.meetings", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var store: EKEventStore?

    static var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func next(around now: Date, skipping: Set<String>) -> Meetings.Next? {
        guard Self.allowed else {
            store = nil
            return nil
        }
        let store = self.store ?? EKEventStore()
        self.store = store
        let span = store.predicateForEvents(withStart: now - Meetings.nowCap, end: now + Meetings.ahead, calendars: nil)
        let events = store.events(matching: span).compactMap(Self.event)
        return Meetings.next(in: events, now: Date(), skipping: skipping)
    }

    private static func event(_ event: EKEvent) -> Meetings.Event? {
        // Bridged as implicitly unwrapped: checked, never trusted.
        guard let start = event.startDate as Date?, let end = event.endDate as Date? else { return nil }
        let type = event.calendar?.type
        return Meetings.Event(
            title: event.title ?? "",
            start: start,
            end: end,
            allDay: event.isAllDay,
            declined: event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false,
            cancelled: event.status == .canceled,
            free: event.availability == .free,
            // Subscribed feeds (sports, holidays) would sit at "now"; a work ICS feed's meetings are skipped too.
            feed: type == .birthday || type == .subscription,
            calendar: event.calendar?.calendarIdentifier ?? ""
        )
    }

    func calendars() -> [Meetings.CalendarInfo] {
        guard Self.allowed else { store = nil; return [] }
        let store = self.store ?? EKEventStore()
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)
        return store.calendars(for: .event)
            // Birthdays and subscribed feeds never count, so there is nothing to choose.
            .filter { $0.type != .birthday && $0.type != .subscription }
            .map { calendar -> Meetings.CalendarInfo in
                // Grey when a calendar has no colour or it won't convert.
                var rgb: [Double] = [0.5, 0.5, 0.5]
                if let srgb, let parts = calendar.cgColor?.converted(to: srgb, intent: .defaultIntent, options: nil)?.components,
                   parts.count >= 3 {
                    rgb = parts.prefix(3).map(Double.init)
                }
                return Meetings.CalendarInfo(id: calendar.calendarIdentifier, title: calendar.title,
                                             account: calendar.source?.title ?? "", red: rgb[0], green: rgb[1], blue: rgb[2])
            }
            .sorted {
                let account = $0.account.localizedStandardCompare($1.account)
                return account == .orderedSame
                    ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                    : account == .orderedAscending
            }
    }
}
