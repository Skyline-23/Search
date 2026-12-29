import Foundation
import URLRules

/// The existing on-disk visit format. UI state and the terms prepared
/// for searching it are never encoded.
public struct Visit: Codable, Sendable {
    public var url: String
    public var key: String
    public var title: String
    public var count: Int
    public var last: Date

    public init(url: String, key: String, title: String, count: Int, last: Date) {
        self.url = url
        self.key = key
        self.title = title
        self.count = count
        self.last = last
    }
}

/// Derived once when a visit enters the store, before the first query.
public struct PageText: Sendable {
    public let address: String
    public let searchable: String
    public let host: String
    public let homepage: Bool
    public let findable: String
    public let trail: [String]
    public var weight = 0.0

    public init(address: String, host: String, homepage: Bool, title: String) {
        self.address = address
        self.host = host
        self.homepage = homepage
        searchable = AddressIdentity.stripped(address)
        findable = title.lowercased() + " " + searchable
        trail = AddressIdentity.trail(of: searchable)
    }

    public var title: Substring {
        Substring(findable.utf8.dropLast(searchable.utf8.count + 1))
    }
}
