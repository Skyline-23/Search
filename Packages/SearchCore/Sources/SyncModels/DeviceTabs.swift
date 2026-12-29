import Foundation

/// One device's open tabs, as the other devices see them.
public struct DeviceTabs: Codable, Equatable, Sendable {
    public struct Page: Codable, Equatable, Hashable, Sendable {
        public var url: String
        public var title: String
        /// The tab group it is in on that device (idea 1093), one of
        /// `groups`. Absent for a tab in none, and from a device that has
        /// no groups or a Search from before them, which reads it as none.
        public var group: UUID?

        public init(url: String, title: String, group: UUID? = nil) {
            self.url = url
            self.title = title
            self.group = group
        }
    }

    /// A tab group on that device: its tabs are the pages that name it, in
    /// the order `tabs` has them.
    public struct Group: Codable, Equatable, Hashable, Sendable {
        public var id: UUID
        public var name: String
        /// Its colour's number, as the Mac's TabGroup keeps it; absent: none.
        public var colour: Int?
        public var collapsed: Bool?

        public init(id: UUID, name: String, colour: Int? = nil, collapsed: Bool? = nil) {
            self.id = id
            self.name = name
            self.colour = colour
            self.collapsed = collapsed
        }
    }

    public var name: String
    /// "ios" or "macos".
    public var platform: String
    public var at: Date
    public var tabs: [Page]
    /// Absent while no tab is in a group (or groups are off there), so a
    /// device without them writes the same JSON it always has.
    public var groups: [Group]?

    public init(name: String, platform: String, at: Date, tabs: [Page], groups: [Group]? = nil) {
        self.name = name
        self.platform = platform
        self.at = at
        self.tabs = tabs
        self.groups = groups
    }

    /// The pages by group, in the groups' order, then those in none; a
    /// page naming a group the list doesn't have is in none.
    public var sections: [(group: Group?, pages: [Page])] {
        guard let groups, !groups.isEmpty else { return tabs.isEmpty ? [] : [(nil, tabs)] }
        let ids = Set(groups.map(\.id))
        var byGroup = [UUID: [Page]]()
        var loose = [Page]()
        for page in tabs {
            if let id = page.group, ids.contains(id) {
                byGroup[id, default: []].append(page)
            } else {
                loose.append(page)
            }
        }
        var sections: [(Group?, [Page])] = groups.compactMap { group in
            byGroup[group.id].map { (group, $0) }
        }
        if !loose.isEmpty { sections.append((nil, loose)) }
        return sections
    }
}

/// The settings every device shares, and only these.
public struct SharedSettings: Codable, Equatable, Sendable {
    /// Engine's raw value.
    public var engine: String?
    /// The custom engine's template.
    public var custom: String?
    /// The custom engine's suggestions address: https, with %s where the
    /// words go. Nil or empty, and it has none, as before.
    public var suggest: String?
    /// Look's raw value.
    public var look: String?

    public init(engine: String? = nil, custom: String? = nil, suggest: String? = nil, look: String? = nil) {
        self.engine = engine
        self.custom = custom
        self.suggest = suggest
        self.look = look
    }
}

/// Filtering happens before a record is encoded. The source order is
/// the tie breaker for two tabs with exactly the same address.
extension DeviceTabs {
    /// The tabs that go up: ordinary web pages, no pin, never a private tab,
    /// each address once.
    public static func pages(_ tabs: [(url: URL?, title: String, shy: Bool, pinned: Bool)]) -> [DeviceTabs.Page] {
        pages(tabs.map { (url: $0.url, title: $0.title, shy: $0.shy, pinned: $0.pinned, group: nil) })
    }

    /// The same, each with the group it is in (idea 1093).
    public static func pages(_ tabs: [(url: URL?, title: String, shy: Bool, pinned: Bool, group: UUID?)]) -> [DeviceTabs.Page] {
        var seen = Set<String>()
        return tabs.compactMap { tab in
            guard !tab.shy, !tab.pinned, let url = tab.url,
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  seen.insert(url.absoluteString).inserted
            else { return nil }
            return DeviceTabs.Page(url: url.absoluteString, title: tab.title, group: tab.group)
        }
    }
}
