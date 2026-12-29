import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// One post of a live folder's feed: opened as a bookmark is, never a pin.
public struct FeedItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var link: URL

    public init(id: UUID, title: String, link: URL) {
        self.id = id
        self.title = title
        self.link = link
    }
}

/// Feed parsing and discovery operate on bytes already read by a client.
public enum Feed {
    public static let most = 12

    /// What a feed said: its name, its address (the one found, when a page's
    /// was given), and its latest posts, at most Feed.most.
    public struct Read: Equatable, Sendable {
        public let title: String
        public let feed: URL
        public let items: [FeedItem]
    }

    public static let maxBytes = 2_000_000

    /// What was typed, as an address: a bare `example.com/feed` is https.
    public static func address(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        let full = text.contains("://") ? text : "https://" + text
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// A refetch's posts wearing the ids they already had, by link, so the
    /// column doesn't draw the same post anew and an unchanged feed changes
    /// nothing on disk.
    public static func keepingIDs(_ fresh: [FeedItem], from old: [FeedItem]) -> [FeedItem] {
        let ids = Dictionary(old.map { ($0.link, $0.id) }, uniquingKeysWith: { a, _ in a })
        return fresh.map { item in
            var item = item
            if let id = ids[item.link] { item.id = id }
            return item
        }
    }

    // MARK: - reading

    /// RSS 2.0 (and 1.0) or Atom; nil for anything else, a web page among
    /// them. A feed that breaks off part way keeps the posts read before.
    public static func parse(_ data: Data, url: URL) -> Read? {
        let reader = FeedReader(base: url)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        parser.parse()
        guard reader.isFeed else { return nil }
        var seen = Set<URL>()
        let items = reader.items.filter { seen.insert($0.link).inserted }.prefix(Feed.most)
        let title = clean(reader.title ?? "", html: false)
        return Read(title: title.isEmpty ? (url.host() ?? "Live Folder") : title, feed: url, items: Array(items))
    }

    /// A page's own feed: the first `<link rel="alternate">` of an RSS or
    /// Atom type in it, against the page's address.
    public static func discover(_ data: Data, page: URL) -> URL? {
        guard let html = String(data: data.prefix(maxBytes), encoding: .utf8)
                ?? String(data: data.prefix(maxBytes), encoding: .isoLatin1) else { return nil }
        let tags = html.matches(of: #/<link\b[^>]*>/#.ignoresCase())
        for tag in tags {
            let attributes = Self.attributes(String(tag.output))
            let rel = (attributes["rel"] ?? "").lowercased().split(separator: " ")
            let type = (attributes["type"] ?? "").lowercased()
            guard rel.contains("alternate"), type == "application/rss+xml" || type == "application/atom+xml",
                  let href = attributes["href"].map({ decode($0) }),
                  let url = URL(string: href.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: page)?.absoluteURL,
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
            else { continue }
            return url
        }
        return nil
    }

    /// A tag's attributes, names lowercased, quoted either way or not.
    private static func attributes(_ tag: String) -> [String: String] {
        var out: [String: String] = [:]
        for match in tag.matches(of: #/([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/#) {
            let value = match.output.2 ?? match.output.3 ?? match.output.4 ?? ""
            out[String(match.output.1).lowercased()] = String(value)
        }
        return out
    }

    /// A title as a line: tags taken out of one sent as HTML, entities a
    /// feed escaped twice read, and the spaces made one.
    static func clean(_ text: String, html: Bool) -> String {
        var text = text
        if html { text = text.replacing(#/<[^>]*>/#, with: "") }
        text = decode(text)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The entities a title carries most: &amp; and friends, and numbers.
    static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
                     "#39": "'", "hellip": "…", "mdash": "—", "ndash": "–", "rsquo": "’", "lsquo": "‘",
                     "rdquo": "”", "ldquo": "“"]
        return text.replacing(#/&(#[xX][0-9A-Fa-f]{1,6}|#[0-9]{1,7}|[A-Za-z]{2,8});/#) { match in
            let name = String(match.output.1)
            if let known = named[name] ?? named[name.lowercased()] { return known }
            let number: UInt32?
            if name.hasPrefix("#x") || name.hasPrefix("#X") { number = UInt32(name.dropFirst(2), radix: 16) }
            else if name.hasPrefix("#") { number = UInt32(name.dropFirst()) }
            else { number = nil }
            return number.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(match.output.0)
        }
    }
}

/// XMLParser's delegate for RSS and Atom: the feed's title, and each post's
/// title and link. Text is taken from the title, link and guid directly in a
/// channel, feed, item or entry, so a post's source or media title is not.
private final class FeedReader: NSObject, XMLParserDelegate {
    let base: URL
    var isFeed = false
    var title: String?
    var items: [FeedItem] = []

    private var path: [String] = []
    private var inPost = false
    private var postTitle: String?
    private var postHTML = false
    private var postLink: String?
    private var postGuid: String?
    private var guidIsLink = true
    /// The element whose text is being gathered, and how deep it started.
    private var gathering: (name: String, depth: Int)?
    private var text = ""
    private var titleHTML = false

    init(base: URL) { self.base = base }

    private static func local(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init)?.lowercased() ?? name.lowercased()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        let name = Self.local(elementName)
        let parent = path.last
        path.append(name)
        if path.count == 1 { isFeed = ["rss", "feed", "rdf"].contains(name) }
        guard isFeed, gathering == nil else { return }
        switch name {
        case "item", "entry":
            inPost = true
            postTitle = nil; postLink = nil; postGuid = nil; postHTML = false; guidIsLink = true
        case "title" where parent == "item" || parent == "entry" || parent == "channel" || parent == "feed":
            gathering = (name, path.count)
            text = ""
            titleHTML = ["html", "xhtml"].contains(attributes["type"]?.lowercased() ?? "")
        case "link" where inPost && (parent == "item" || parent == "entry"):
            if let href = attributes["href"] {
                // Atom: the page is the alternate link, or one with no rel.
                let rel = attributes["rel"]?.lowercased() ?? "alternate"
                if rel == "alternate", postLink == nil { postLink = href }
            } else {
                gathering = (name, path.count)
                text = ""
            }
        case "guid" where inPost && parent == "item":
            guidIsLink = attributes["isPermaLink"]?.lowercased() != "false"
            gathering = (name, path.count)
            text = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if gathering != nil { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if gathering != nil, let string = String(data: CDATABlock, encoding: .utf8) { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let name = Self.local(elementName)
        defer { path.removeLast() }
        if let gathering, gathering.depth == path.count, gathering.name == name {
            self.gathering = nil
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "title":
                if inPost { postTitle = value; postHTML = titleHTML } else if title == nil { title = value }
            case "link": if postLink == nil, !value.isEmpty { postLink = value }
            case "guid": postGuid = value
            default: break
            }
            return
        }
        guard (name == "item" || name == "entry"), inPost else { return }
        inPost = false
        let raw = postLink ?? (guidIsLink ? postGuid : nil)
        guard let raw, let link = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base)?.absoluteURL,
              let scheme = link.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return }
        var said = Feed.clean(postTitle ?? "", html: postHTML)
        // No title: where it goes, as a bookmark with none reads.
        if said.isEmpty { said = (link.host() ?? "") + (link.path() == "/" ? "" : link.path()) }
        items.append(FeedItem(id: UUID(), title: String(said.prefix(300)), link: link))
        // Enough, with room for repeats: the rest of a long feed goes unread.
        if items.count >= Feed.most * 2 { parser.abortParsing() }
    }
}
