import Foundation
import URLRules

/// Precompute matching text per bookmark revision. The URL and visible
/// title stay intact for the selected results. A tie keeps tree order.
public struct BookmarkIndex: Sendable {
    public struct Page: Sendable {
        public let name: String
        public let url: URL
        fileprivate let title: String
        fileprivate let address: String
        fileprivate let length: Int
        fileprivate let findable: String

        public init?(name: String, url: URL) {
            guard ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            self.name = name
            self.url = url
            title = name.lowercased()
            address = AddressIdentity.stripped(url.absoluteString)
            length = address.count
            findable = title + " " + address
        }
    }

    private let pages: [Page]

    public init(pages: [Page]) { self.pages = pages }

    /// Exact results precede history by default. Typo matches always follow it.
    public func matches(_ typed: String, limit: Int, cancelled: () -> Bool = { false })
        -> (found: [Page], slips: [Page]) {
        let needle = typed.trimmingCharacters(in: .whitespaces).lowercased()
        let words = needle.split(whereSeparator: \.isWhitespace).map(String.init)
        guard limit > 0, needle.count >= 2, let first = words.first else { return ([], []) }
        let bare = AddressIdentity.stripped(needle)
        let query = words.map { Fuzzy.Word(Array($0.utf8)) }
        var best: [(site: Page, score: Int)] = []
        for (offset, site) in pages.enumerated() {
            if offset.isMultiple(of: 128), cancelled() { return ([], []) }
            // No later typo can displace a list full of exact matches.
            let exactOnly = best.count == limit && best.last?.score != 0
            guard let found = Fuzzy.match(query, in: site.findable, exactOnly: exactOnly) else { continue }
            let score = found == 0 ? 0
                : site.address.hasPrefix(bare) ? 3
                : site.title.hasPrefix(needle) || site.title.split(separator: " ").contains(where: { $0.hasPrefix(first) }) ? 2
                : 1
            let at = best.firstIndex {
                score > $0.score || (score == $0.score && site.length < $0.site.length)
            } ?? best.endIndex
            guard at < limit else { continue }
            best.insert((site, score), at: at)
            if best.count > limit { best.removeLast() }
        }
        return (best.filter { $0.score > 0 }.map(\.site), best.filter { $0.score == 0 }.map(\.site))
    }
}
