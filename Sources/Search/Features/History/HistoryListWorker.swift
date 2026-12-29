import Foundation

/// A History page only needs the prepared rows for its current store revision.
/// This worker belongs to a single visible panel and never outlives its reads.
actor HistoryListWorker {
    struct Page: Sendable {
        var traces: [History.Trace] = []
        var lines: [Line] = []
    }

    struct Line: Identifiable, Sendable {
        enum Kind: Sendable {
            case day(Date)
            case trace(History.Trace, first: Bool, last: Bool)
        }
        let id: String
        let kind: Kind
    }

    private struct Index {
        let version: History.ListVersion
        let calendar: Calendar
        let days: [(Date, [History.ListEntry])]

        init(_ snapshot: History.ListSnapshot, calendar: Calendar) {
            version = snapshot.version
            self.calendar = calendar
            // The snapshot is already newest first. Grouping preserves that
            // order, so there's no second sort within a day.
            let grouped = Dictionary(grouping: snapshot.entries()) { calendar.startOfDay(for: $0.trace.last) }
            days = grouped.keys.sorted(by: >).map { ($0, grouped[$0] ?? []) }
        }
    }

    private var index: Index?

    func page(_ snapshot: History.ListSnapshot, matching query: String, calendar: Calendar = .current) -> Page? {
        guard !Task.isCancelled else { return nil }
        if index?.version != snapshot.version || index?.calendar != calendar {
            index = Index(snapshot, calendar: calendar)
        }
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        var page = Page()
        for (day, entries) in index?.days ?? [] {
            guard !Task.isCancelled else { return nil }
            let rows = needle.isEmpty ? entries : entries.filter { $0.matches(needle) }
            guard !rows.isEmpty else { continue }
            page.lines.append(Line(id: "day " + day.description, kind: .day(day)))
            for (position, row) in rows.enumerated() {
                page.traces.append(row.trace)
                page.lines.append(Line(id: row.trace.id, kind: .trace(row.trace, first: position == 0,
                                                                      last: position == rows.count - 1)))
            }
        }
        return page
    }
}
