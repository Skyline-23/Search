import Foundation

/// The persisted shape used by the Mac and iPhone. A missing URL denotes a
/// folder. Display labels and the platform's URL formatting live in the app.
public struct BookmarkNode: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var url: String?
    public var children: [BookmarkNode]?
    public var isFolder: Bool { url == nil }

    public init(id: UUID = UUID(), title: String, url: String? = nil, children: [BookmarkNode]? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.children = children
    }

    public static func folder(_ title: String, _ children: [BookmarkNode]) -> Self {
        Self(title: title, url: nil, children: children)
    }
}
