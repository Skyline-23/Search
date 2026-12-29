import Foundation

public struct SpaceRoute: Equatable, Identifiable, Sendable {
    /// A host, lowercased, without www.: "notion.so".
    public var site: String
    public var space: UUID
    public var id: String { site }

    /// As it is kept in the settings: a plain dictionary, readable with
    /// `defaults read`.
    public var plist: [String: String] { ["site": site, "space": space.uuidString] }

    public init(site: String, space: UUID) {
        self.site = site
        self.space = space
    }

    public init?(plist: Any) {
        guard let entry = plist as? [String: String],
              let site = entry["site"].flatMap(SpaceRoutes.site), let space = entry["space"].flatMap(UUID.init)
        else { return nil }
        self.init(site: site, space: space)
    }
}

/// Web links from other apps may use the user's fallback. A link opened
/// in a new tab by a page must match an explicit rule to leave its space.
public enum SpaceRoutes {
    // MARK: - sites

    /// What was typed, as the site a rule keeps: "https://www.Notion.so/x",
    /// "notion.so" and "*.notion.so" are all "notion.so". Nil for anything
    /// that isn't a host.
    public static func site(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("*.") { text.removeFirst(2) }
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let host = URLComponents(string: text)?.host else { return nil }
        return clean(host)
    }

    /// The site of a web address; nil for anything but http and https.
    public static func site(of url: URL) -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host else { return nil }
        return clean(host.lowercased())
    }

    private static func clean(_ host: String) -> String? {
        var host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www."), host.dropFirst(4).contains(".") { host.removeFirst(4) }
        guard !host.isEmpty, host.count <= 253,
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == ":" })
        else { return nil }
        // An IPv6 address as it is; a name has no empty label, and one with
        // no dot is only ever localhost.
        if host.contains(":") { return host }
        guard host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty }),
              host.contains(".") || host == "localhost"
        else { return nil }
        return host
    }

    // MARK: - matching

    /// The rule for an address: the one whose site is its host or a domain
    /// of it, the longest such site when more than one is.
    public static func match(_ url: URL, in routes: [SpaceRoute]) -> SpaceRoute? {
        guard let host = site(of: url) else { return nil }
        return bestMatch(host, in: routes)
    }

    /// Preserve the first rule on ties. A rule for a deleted space never
    /// falls through to a less specific parent domain.
    private static func bestMatch(_ host: String, in routes: [SpaceRoute]) -> SpaceRoute? {
        let literal = host.contains(":")
        var best: SpaceRoute?
        for route in routes {
            if host == route.site { return route }
            guard !literal, host.hasSuffix("." + route.site) else { continue }
            if route.site.count > (best?.site.count ?? -1) { best = route }
        }
        return best
    }

    public static func space<Destination>(for url: URL, routes: [SpaceRoute], on: Bool,
                                          spaces: @autoclosure () -> [UUID: Destination]) -> Destination? {
        guard on, let route = match(url, in: routes) else { return nil }
        return spaces()[route.space]
    }

    public static func space<Destination>(forOutside url: URL, routes: [SpaceRoute], other: UUID?,
                                          on: Bool, spaces: @autoclosure () -> [UUID: Destination]) -> Destination? {
        guard on, let host = site(of: url) else { return nil }
        let available = spaces()
        if let rule = bestMatch(host, in: routes), let destination = available[rule.space] { return destination }
        return other.flatMap { available[$0] }
    }
}
