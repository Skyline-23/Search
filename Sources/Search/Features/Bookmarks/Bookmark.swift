import BookmarkFormat
import Foundation

typealias Bookmark = BookmarkNode

extension Bookmark {
    /// A bookmark whose name was emptied, as in Chrome and Safari: on the
    /// bar it is its icon alone. There is no setting; emptying it is the
    /// choice. A folder always has a name.
    var unnamed: Bool {
        !isFolder && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What a list reads it as: its name, or for one without, its address
    /// as the address field shows it, so the list is still readable.
    var label: String {
        guard unnamed else { return title }
        return url.flatMap { URL(string: $0) }.map(Address.pretty) ?? url ?? ""
    }

    var host: String? {
        url.flatMap { URL(string: $0)?.host()?.lowercased() }
    }

    var address: URL? {
        url.flatMap { URL(string: $0) }
    }

    static func site(_ title: String, _ url: URL) -> Bookmark {
        Bookmark(title: title.isEmpty ? Address.pretty(url) : title, url: url.absoluteString, children: nil)
    }
}
