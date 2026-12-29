import Foundation
import URLRules

/// Each host supplies its reversible address spelling. The ledger can
/// cross executors without capturing a window or its display preferences.
public protocol HistoryAddress: Sendable {
    static func editable(_ url: URL) -> String
}

/// Visits and the derived indexes always travel together. A worker can
/// prepare a change to a copy while a window continues to query the original.
/// The host owns publication, persistence and its URL display convention.
public struct HistoryLedger: Sendable {
    private let display: any HistoryAddress.Type
    private let epoch: Date
    public private(set) var visits: [String: Visit] = [:]
    public private(set) var pageText: [String: PageText] = [:]
    public private(set) var weights: [String: Double] = [:]
    public private(set) var visitedHosts: Set<String> = []

    public init(epoch: Date = Date(), display: any HistoryAddress.Type) {
        self.epoch = epoch
        self.display = display
    }

    public func index(knownSites: [HistoryIndex.KnownSite]) -> HistoryIndex {
        HistoryIndex(visits: visits, pageText: pageText, weights: weights, visitedHosts: visitedHosts,
                     epoch: epoch, knownSites: knownSites)
    }

    public mutating func clear() {
        self = Self(epoch: epoch, display: display)
    }

    /// Visits counted at most: far more than anyone makes, and room to add.
    public static let mostVisits = HistoryIndex.mostVisits
    /// Places kept: in the file, and in memory once a session has run long
    /// enough to be cut (see `prune`).
    public static let cap = 2_000
    /// How far memory may run past `cap` before it is cut back to it, so a
    /// busy day's browsing sorts the history once every few hundred pages
    /// and not once for each. Also how many of the newest places the cut
    /// keeps whatever they score.
    public static let slack = 250

    private static func isWeb(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    private func pageText(for url: URL, title: String = "") -> PageText {
        var shownURL = url
        if var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.fragment = nil
            shownURL = parts.url ?? url
        }
        let address = display.editable(shownURL)
        let host = (shownURL.host()?.lowercased() ?? "")
        let bareHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let path = shownURL.path()
        return PageText(address: address, host: bareHost, homepage: path.isEmpty || path == "/", title: title)
    }

    private mutating func remember(_ visit: Visit, url: URL? = nil) {
        guard let page = url ?? URL(string: visit.url) else { return }
        var text = pageText(for: page, title: visit.title)
        text.weight = weight(of: visit)
        if let old = pageText[visit.key] { credit(old, by: -old.weight) }
        credit(text, by: text.weight)
        pageText[visit.key] = text
        if !text.host.isEmpty { visitedHosts.insert(text.host) }
    }

    private func weight(of visit: Visit) -> Double {
        Double(visit.count) * exp(visit.last.timeIntervalSince(epoch) / HistoryIndex.fading)
    }

    private mutating func credit(_ text: PageText, by weight: Double) {
        for prefix in text.trail {
            let had = weights[prefix] ?? 0
            let now = had + weight
            // Taking the last page's share back out leaves nothing, or a
            // crumb of rounding, and either way the prefix is no longer
            // anyone's: left in, every address ever visited keeps a key here.
            weights[prefix] = now > had * 1e-9 ? now : nil
        }
    }

    private mutating func forgetText(for key: String) {
        if let old = pageText[key] { credit(old, by: -old.weight) }
        let host = pageText.removeValue(forKey: key)?.host
        guard let host, !host.isEmpty,
              !pageText.values.contains(where: { $0.host == host })
        else { return }
        visitedHosts.remove(host)
    }

    public static func homepage(of url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.user = nil
        parts.password = nil
        parts.percentEncodedPath = "/"
        parts.percentEncodedQuery = nil
        parts.fragment = nil
        return parts.url
    }

    @discardableResult
    public mutating func record(_ url: URL, title: String, at now: Date) -> Bool {
        guard Self.isWeb(url), let url = AddressIdentity.kept(url) else { return false }
        let key = AddressIdentity.identity(for: url)
        guard !key.isEmpty else { return false }
        let text = pageText(for: url)

        // Reading a deep page is also, in the way that matters here, another
        // visit to the site. Without this, typing three letters offers the
        // article you happened to open last week rather than the front page —
        // and nobody types a domain meaning to land halfway down it.
        if !text.homepage, let homeURL = Self.homepage(of: url) {
            let root = AddressIdentity.identity(for: homeURL)
            var home = visits[root] ?? Visit(
                url: homeURL.absoluteString, key: root, title: "", count: 0, last: now
            )
            home.count = min(Self.mostVisits, home.count + 1)
            home.last = now
            visits[root] = home
            remember(home, url: homeURL)
        }

        if var seen = visits[key] {
            seen.count = min(Self.mostVisits, seen.count + 1)
            seen.last = now
            seen.url = url.absoluteString
            if !title.isEmpty { seen.title = title }
            visits[key] = seen
        } else {
            visits[key] = Visit(
                url: url.absoluteString,
                key: key,
                title: title,
                count: 1,
                last: now
            )
        }
        if let seen = visits[key] { remember(seen, url: url) }
        prune()
        return true
    }

    /// Memory is cut back to `cap` places once it is `slack` past it: otherwise
    /// a session that never restarts holds, and the field scans on every key,
    /// every page it has ever seen. The newest `slack` places stay whatever
    /// they score — a page opened a minute ago scores about 1, under any older
    /// page visited twice, and it must not leave the History window and the
    /// field while it is still the page you are on. The rest of the cap goes
    /// to the highest `score`, the order the file keeps (see `write`, which
    /// holds the file to the top `cap` alone). What goes takes its text and
    /// its share of every prefix with it.
    private mutating func prune() {
        guard visits.count > Self.cap + Self.slack else { return }
        let now = Date()
        let newest = visits.values.sorted { $0.last > $1.last }.prefix(Self.slack)
        var kept = Set(newest.map(\.key))
        let best = Self.ranked(visits.values.filter { !kept.contains($0.key) }, now: now)
            .prefix(Self.cap - Self.slack)
        kept.formUnion(best.map(\.key))
        let dropped = Set(visits.keys).subtracting(kept)
        visits = visits.filter { kept.contains($0.key) }
        for key in dropped {
            if let old = pageText.removeValue(forKey: key) { credit(old, by: -old.weight) }
        }
        // Once, not as each page goes: asking whether another page still has
        // the host, for each of a few hundred, would scan the rest each time.
        visitedHosts = Set(pageText.values.lazy.map(\.host).filter { !$0.isEmpty })
    }

    /// Somewhere another browser has been. Counted as it was counted there,
    /// so a site visited daily for a year outranks one seen once — the day
    /// you switch, the field already knows you.
    @discardableResult
    public mutating func take(_ url: URL, title: String, count: Int, last: Date) -> Bool {
        guard Self.isWeb(url), let url = AddressIdentity.kept(url) else { return false }
        let key = AddressIdentity.identity(for: url)
        guard !key.isEmpty else { return false }
        if var seen = visits[key] {
            // The larger of the two, not their sum: the same browser brought
            // in again must not count every visit twice.
            seen.count = min(Self.mostVisits, max(seen.count, count))
            if last > seen.last { seen.last = last }
            if seen.title.isEmpty { seen.title = title }
            visits[key] = seen
            remember(seen, url: url)
        } else {
            let visit = Visit(url: url.absoluteString, key: key, title: title, count: min(max(count, 0), Self.mostVisits), last: last)
            visits[key] = visit
            remember(visit, url: url)
        }
        prune()
        return true
    }

    public mutating func retitle(_ key: String, to title: String) {
        guard !title.isEmpty, var seen = visits[key], seen.title != title else { return }
        seen.title = title
        visits[key] = seen
        remember(seen)
    }

    public mutating func remove(_ keys: Set<String>) {
        if keys.count == 1, let key = keys.first {
            forgetText(for: key)
            visits[key] = nil
            return
        }
        guard !keys.isEmpty else { return }
        for key in keys {
            if let old = pageText.removeValue(forKey: key) { credit(old, by: -old.weight) }
            visits[key] = nil
        }
        visitedHosts = Set(pageText.values.lazy.map(\.host).filter { !$0.isEmpty })
    }

    private static func score(_ visit: Visit, now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(visit.last) / 86_400)
        return Double(visit.count) * exp(-days / 30)
    }

    /// Highest score first. Each page is scored once, not on every compare.
    private static func ranked<S: Sequence>(_ visits: S, now: Date) -> [Visit] where S.Element == Visit {
        visits.map { ($0, score($0, now: now)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// The file keeps the highest scoring visits. Live memory additionally
    /// reserves room for the newest pages throughout this session.
    public static func forFile(_ visits: [String: Visit], now: Date) -> [Visit] {
        Array(ranked(visits.values, now: now).prefix(cap))
    }

    /// Restore the archive and report whether old addresses need rewriting.
    public mutating func restore(_ list: [Visit]) -> Bool {
        clear()
        var cleaned = false
        let mostVisits = Self.mostVisits
        // Keys written by an older Search can meet under the new rule:
        // they are merged, never trusted to be unique.
        var loaded = Dictionary(list.map { saved in
            var visit = saved
            // A count from a file edited by hand is held to a sane range,
            // so adding to it can't overflow.
            visit.count = min(max(visit.count, 0), mostVisits)
            if let url = URL(string: visit.url) {
                // An address kept with a name and password in it, by a Search
                // from before they were taken off, loses them here.
                if let clean = AddressIdentity.kept(url), clean.absoluteString != visit.url {
                    visit.url = clean.absoluteString
                    cleaned = true
                }
                visit.key = AddressIdentity.identity(for: url)
            }
            return (visit.key, visit)
        }, uniquingKeysWith: { Self.merged($0, $1, mostVisits: mostVisits) })
        Self.rehomeCredits(&loaded, mostVisits: mostVisits)
        visits = loaded
        for visit in loaded.values {
            guard let url = URL(string: visit.url) else { continue }
            var text = pageText(for: url, title: visit.title)
            text.weight = Double(visit.count) * exp(visit.last.timeIntervalSince(epoch) / HistoryIndex.fading)
            for prefix in text.trail { weights[prefix, default: 0] += text.weight }
            pageText[visit.key] = text
            if !text.host.isEmpty { visitedHosts.insert(text.host) }
        }
        return cleaned
    }

    /// The same page twice: its visits added up, the latest date, and a
    /// title if either had one.
    private static func merged(_ a: Visit, _ b: Visit, mostVisits: Int) -> Visit {
        var kept = a.last >= b.last ? a : b
        kept.count = min(mostVisits, a.count.addingReportingOverflow(b.count).overflow ? mostVisits : a.count + b.count)
        if kept.title.isEmpty { kept.title = a.last >= b.last ? b.title : a.title }
        return kept
    }

    /// Before 1.0.4, every deep page also credited https:// and its host
    /// without www, whatever the scheme, port or www the page was on. Such a
    /// credit, with no title and nothing else on its own origin, moves to the
    /// front door its pages actually used: left where it was, it would be
    /// offered next to the one new visits credit, the same site twice.
    private static func rehomeCredits(_ visits: inout [String: Visit], mostVisits: Int) {
        // Visits per front door, by host without www, from the deeper pages.
        var doors: [String: [String: Int]] = [:]
        var homes: [String: URL] = [:]
        for visit in visits.values {
            guard let url = URL(string: visit.url), let host = url.host()?.lowercased(),
                  !(url.path().isEmpty || url.path() == "/"),
                  let home = homepage(of: url)
            else { continue }
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            let door = AddressIdentity.identity(for: home)
            doors[bare, default: [:]][door, default: 0] += visit.count
            homes[door] = home
        }
        for (key, credit) in visits {
            guard credit.title.isEmpty,
                  let url = URL(string: credit.url),
                  url.scheme == "https", url.port == nil, url.query() == nil,
                  url.path().isEmpty || url.path() == "/",
                  let host = url.host()?.lowercased(), !host.hasPrefix("www."),
                  let used = doors[host], used[key] == nil,
                  let door = used.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value })?.key,
                  let doorURL = homes[door]
            else { continue }
            visits[key] = nil
            let moved = Visit(url: doorURL.absoluteString, key: door, title: "", count: credit.count, last: credit.last)
            visits[door] = visits[door].map { merged($0, moved, mostVisits: mostVisits) } ?? moved
        }
    }

}
