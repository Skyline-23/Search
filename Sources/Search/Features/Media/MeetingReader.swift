import Combine
import CoreGraphics
import EventKit
import Foundation

/// The calendar store and the one queue it is used on. EventKit answers
/// from another process, and the main thread must not wait on it. No store
/// while access is missing; a fresh one once it is back.
final class MeetingReader: MeetingSource, @unchecked Sendable {
    // Unchecked: `store` is only ever touched on `queue`.
    private let queue = DispatchQueue(label: "com.officecommun.search.meetings", qos: .utility)
    private var store: EKEventStore?

    var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    /// Use a separate store for the prompt so the next read sees the new grant.
    func ask() async -> Bool {
        if allowed { return true }
        return await Task.detached(priority: .userInitiated) {
            (try? await EKEventStore().requestFullAccessToEvents()) ?? false
        }.value
    }

    func drop() { queue.async { self.store = nil } }

    /// The events from `nowCap` back (older ones can't show "now") to 15 minutes
    /// on; nil without access.
    func next(around now: Date, skipping: Set<String>) -> AnyPublisher<Meetings.Next?, Never> {
        Just(now).receive(on: queue).map { [self] now -> Meetings.Next? in
            guard allowed else {
                store = nil
                return nil
            }
            let store = self.store ?? EKEventStore()
            self.store = store
            let span = store.predicateForEvents(withStart: now - Meetings.nowCap, end: now + Meetings.ahead, calendars: nil)
            let events = store.events(matching: span).compactMap(Self.event)
            return Meetings.next(in: events, now: Date(), skipping: skipping)
        }.eraseToAnyPublisher()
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

    /// Read on the queue like the events. While the clock is off there is
    /// no store to borrow, so one is made for this read and let go.
    func calendars() -> AnyPublisher<[Meetings.CalendarInfo], Never> {
        Just(()).receive(on: queue).map { [self] _ -> [Meetings.CalendarInfo] in
            guard allowed else { return [] }
            let store = self.store ?? EKEventStore()
            let srgb = CGColorSpace(name: CGColorSpace.sRGB)
            let list = store.calendars(for: .event)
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
            return list
        }.eraseToAnyPublisher()
    }
}
