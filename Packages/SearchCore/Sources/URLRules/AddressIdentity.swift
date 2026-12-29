import Foundation

/// The stored URL and its lookup key serve different purposes. Keep spelling
/// in the stored URL, strip user information from both and normalize only the key.
public enum AddressIdentity {
    /// URL identity ignores fragments and a path's trailing slashes, as
    /// popularity does (`trail`), normalizes the scheme and host, and keeps
    /// the rest of the path and the query as spelled.
    public static func identity(for url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        // x.com and x.com/, team/api and team/api/: one page each.
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        return parts.string ?? url.absoluteString
    }

    /// A page as it is kept: without a name and password written into its
    /// address. They were never part of which page it is, and the history
    /// file is no place for a password. Nil if they can't be taken off.
    public static func kept(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        guard parts.user != nil || parts.password != nil else { return url }
        parts.user = nil
        parts.password = nil
        return parts.url
    }

    public static func trail(of searchable: String) -> [String] {
        let own = searchable.hasSuffix("/") ? String(searchable.dropLast()) : searchable
        let path = own.prefix { $0 != "?" && $0 != "#" }
        var trail = path.indices.filter { path[$0] == "/" }.map { String(path[..<$0]) }
        if path.endIndex < own.endIndex { trail.append(String(path)) }
        return trail + [own]
    }

    public static func stripped(_ address: String) -> String {
        var text = address.trimmingCharacters(in: .whitespaces).lowercased()
        for scheme in ["https://", "http://"] where text.hasPrefix(scheme) {
            text = String(text.dropFirst(scheme.count))
        }
        if text.hasPrefix("www.") { text = String(text.dropFirst(4)) }
        return text
    }
}
