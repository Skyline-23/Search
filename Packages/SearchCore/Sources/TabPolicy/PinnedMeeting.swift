import Foundation

/// Countdown policy for calendar pins (#2711). No account or EventKit access.
public enum PinnedMeeting {
    /// One event as the badge needs it, copied off EventKit's object so it
    /// can leave the queue that read it.
    public struct Event: Equatable, Sendable {
        public let title: String
        public let start: Date
        public let end: Date
        public let allDay: Bool
        public let declined: Bool
        public let cancelled: Bool
        public let free: Bool
        /// From a birthdays or subscribed calendar: nothing to join.
        public let feed: Bool
        /// Its calendar's identifier, for the calendars you chose to leave out.
        public let calendar: String

        public init(title: String, start: Date, end: Date, allDay: Bool, declined: Bool,
                    cancelled: Bool, free: Bool, feed: Bool, calendar: String) {
            self.title = title
            self.start = start
            self.end = end
            self.allDay = allDay
            self.declined = declined
            self.cancelled = cancelled
            self.free = free
            self.feed = feed
            self.calendar = calendar
        }
    }

    /// What a calendar pin shows: "5m" or "now" on the square, "Team sync,
    /// in 5 min" for the tooltip and VoiceOver.
    public struct Next: Equatable, Sendable {
        public let badge: String
        public let label: String
        public let running: Bool
    }

    public static let ahead: TimeInterval = 15 * 60
    /// A long block says "now" this long at most, then gives way.
    public static let nowCap: TimeInterval = 2 * 60 * 60

    /// The soonest timed event starting within `ahead`; else the running one
    /// that started last. An upcoming call is what you can act on, and an
    /// all-afternoon block must not hide it. Events on a calendar in
    /// `skipping` don't count: a work pin need not show a family dinner.
    public static func next(in events: [Event], now: Date, skipping: Set<String> = []) -> Next? {
        var soon: Event?
        var running: Event?
        for event in events {
            guard !event.allDay, !event.declined, !event.cancelled, !event.free, !event.feed,
                  !skipping.contains(event.calendar) else { continue }
            if event.start > now {
                guard event.start.timeIntervalSince(now) <= ahead else { continue }
                if let current = soon, current.start <= event.start { continue }
                soon = event
            } else if now < min(event.end, event.start + nowCap) {
                if let current = running, current.start >= event.start { continue }
                running = event
            }
        }
        func title(_ event: Event) -> String {
            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? "Event" : title
        }
        if let soon {
            // Rounded up: 20 seconds to go still reads "1m", never "0m".
            let minutes = Int((soon.start.timeIntervalSince(now) / 60).rounded(.up))
            return Next(badge: "\(minutes)m", label: "\(title(soon)), in \(minutes) min", running: false)
        }
        if let running {
            return Next(badge: "now", label: "\(title(running)), now", running: true)
        }
        return nil
    }

    /// A calendar site, by the address the pin goes home to: the sites
    /// issue #2711 names, Outlook only on its calendar, not its mail.
    public static func isCalendar(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else { return false }
        switch host {
        case "calendar.google.com", "calendar.notion.so", "calendar.notion.com": return true
        case "outlook.live.com", "outlook.office.com", "outlook.office365.com": return url.path == "/calendar" || url.path.hasPrefix("/calendar/")
        default: return false
        }
    }
}
