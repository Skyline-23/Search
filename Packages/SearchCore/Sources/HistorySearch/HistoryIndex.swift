import Foundation
import URLRules

/// Matches keep the original destination. Only the app turns them into
/// selectable rows, mixing in its commands, open tabs and search engine.
public struct HistoryMatch: Sendable, Equatable {
    public enum Kind: Sendable { case visited, known }
    public let key: String
    public let title: String
    public let url: URL
    public let kind: Kind
}

/// Copy-on-write snapshot. The caller owns the mutable dictionaries and
/// decides whether a result is still current when an asynchronous query ends.
public struct HistoryIndex: Sendable {
    public struct KnownSite: Sendable {
        let host: String
        let title: String
        let findable: String

        public init(host: String, title: String) {
            self.host = host
            self.title = title
            findable = title.lowercased() + " " + host
        }
    }

    public static let mostVisits = 1_000_000_000
    public static let fading = 30.0 * 86_400
    private static let knownWeight = log(1.5)

    private let visits: [String: Visit]
    private let pageText: [String: PageText]
    private let weights: [String: Double]
    private let visitedHosts: Set<String>
    private let epoch: Date
    private let knownSites: [KnownSite]

    public init(visits: [String: Visit], pageText: [String: PageText], weights: [String: Double],
                visitedHosts: Set<String>, epoch: Date, knownSites: [KnownSite]) {
        self.visits = visits
        self.pageText = pageText
        self.weights = weights
        self.visitedHosts = visitedHosts
        self.epoch = epoch
        self.knownSites = knownSites
    }

    /// Best matches first: `score = fit × log(2 + popularity)`.
    public func suggestions(for typed: String, limit: Int = 5, now: Date = Date(),
                            cancelled: () -> Bool = { false }) -> [HistoryMatch] {
        let needle = AddressIdentity.stripped(typed)
        // An empty field proposes nothing. A list of guesses in front of
        // someone who has not yet said what they want is noise, and it is in
        // the way of the one thing they came here to do.
        guard limit > 0, !needle.isEmpty else { return [] }

        let bytes = Array(needle.utf8)
        let words = needle.split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
        let fade = exp(-now.timeIntervalSince(epoch) / Self.fading)
        // Only the best few are kept while scanning, in order, and only those
        // become suggestions. Making one for every match in a big history,
        // only to sort them all and keep five, was work thrown away each key.
        var best: [(HistoryMatch, Double)] = []
        // Higher first, then the shorter key, then whichever came first: the
        // order a stable sort of every match would have left them in.
        func ahead(_ score: Double, _ key: String, of other: (HistoryMatch, Double)) -> Bool {
            score == other.1 ? key.utf8.count < other.0.key.utf8.count : score > other.1
        }
        func offer(_ key: String, _ score: Double, _ make: () -> HistoryMatch?) {
            if best.count == limit, let last = best.last, !ahead(score, key, of: last) { return }
            guard let made = make() else { return }
            best.insert((made, score), at: best.firstIndex { ahead(score, key, of: $0) } ?? best.endIndex)
            if best.count > limit { best.removeLast() }
        }
        func visited(_ visit: Visit, _ text: PageText, _ fit: Double) {
            let popularity = max(0, (text.trail.last.flatMap { weights[$0] } ?? 0) * fade)
            offer(text.address, fit * log(2 + popularity)) {
                URL(string: visit.url).map { HistoryMatch(key: text.address, title: visit.title, url: $0, kind: .visited) }
            }
        }
        func known(_ site: KnownSite, _ fit: Double) {
            offer(site.host, fit * Self.knownWeight) {
                URL(string: "https://" + site.host).map { HistoryMatch(key: site.host, title: site.title, url: $0, kind: .known) }
            }
        }

        for (offset, entry) in pageText.enumerated() {
            if offset.isMultiple(of: 128), cancelled() { return [] }
            let (key, text) = entry
            guard Self.holds(words, text.findable),
                  let fit = Self.fit(bytes, words, address: text.searchable, findable: text.findable),
                  let visit = visits[key]
            else { continue }
            visited(visit, text, fit)
        }
        for site in knownSites where !visitedHosts.contains(site.host) {
            guard Self.holds(words, site.findable),
                  let fit = Self.fit(bytes, words, address: site.host, findable: site.findable)
            else { continue }
            known(site, fit)
        }

        // Room left: a typo (#762), fit 1. Only words of four or more letters can slip.
        guard best.count < limit, needle.count >= 4 else { return best.map(\.0) }
        let fuzzy = words.map(Fuzzy.Word.init)
        guard fuzzy.contains(where: \.allowsTypo) else { return best.map(\.0) }
        for (offset, entry) in pageText.enumerated() {
            if offset.isMultiple(of: 128), cancelled() { return [] }
            let (key, text) = entry
            guard Fuzzy.match(fuzzy, in: text.findable) == 0, let visit = visits[key] else { continue }
            visited(visit, text, 1)
        }
        for site in knownSites where !visitedHosts.contains(site.host) {
            guard Fuzzy.match(fuzzy, in: site.findable) == 0 else { continue }
            known(site, 1)
        }

        return best.map(\.0)
    }

    /// Every word somewhere in the page.
    private static func holds(_ words: [[UInt8]], _ findable: String) -> Bool {
        var findable = findable
        return findable.withUTF8 { text in words.allSatisfy { Fuzzy.contains(text, $0) } }
    }

    /// 4 address starts with it, 3 a word of the host does, 2 every word
    /// starts a word of title or address, 1 found inside a word. Title and
    /// path from three letters: "ui" is in nearly every page.
    private static func fit(_ needle: [UInt8], _ words: [[UInt8]], address: String, findable: String) -> Double? {
        var address = address, findable = findable
        if let named = address.withUTF8({ text -> Double? in
            if text.starts(with: needle) { return 4 }
            let end = text.firstIndex { [UInt8(ascii: "/"), UInt8(ascii: "?"), UInt8(ascii: "#")].contains($0) } ?? text.endIndex
            return Fuzzy.startsWord(needle, in: UnsafeBufferPointer(rebasing: text[..<end])) ? 3 : nil
        }) {
            return named
        }
        guard needle.count >= 3 else { return nil }
        return findable.withUTF8 { text in words.allSatisfy { Fuzzy.startsWord($0, in: text) } ? 2 : 1 }
    }

    /// How often each site has been visited, for site search to weigh one
    /// against another (SiteSearch.match): every page on its host and the
    /// host's subdomains, or under its path for one like google.com/maps —
    /// so a site counts at least as often as any part of it.
    public func visits(to sites: [String], cancelled: () -> Bool = { false }) -> [String: Int] {
        let wanted = Set(sites).map { site -> (site: String, host: String, path: String) in
            let bare = site.lowercased().hasPrefix("www.") ? String(site.lowercased().dropFirst(4)) : site.lowercased()
            let host = bare.split(separator: "/", maxSplits: 1).first.map(String.init) ?? bare
            return (site, host, String(bare.dropFirst(host.count)))
        }
        var counts: [String: Int] = [:]
        for (offset, visit) in visits.values.enumerated() {
            if offset.isMultiple(of: 128), cancelled() { return [:] }
            guard let text = pageText[visit.key] else { continue }
            for one in wanted where text.host == one.host || text.host.hasSuffix("." + one.host) {
                if !one.path.isEmpty {
                    guard text.searchable.hasPrefix(one.host + one.path) else { continue }
                    let rest = text.searchable.dropFirst(one.host.count + one.path.count)
                    guard rest.first.map({ "/?#".contains($0) }) ?? true else { continue }
                }
                counts[one.site, default: 0] = min(Self.mostVisits, counts[one.site, default: 0] + min(Self.mostVisits, max(0, visit.count)))
            }
        }
        return counts
    }
}
