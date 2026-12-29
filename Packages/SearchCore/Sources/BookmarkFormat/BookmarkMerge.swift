import Foundation

/// The same merge rules apply to a file and a direct browser import. Only
/// direct imports remember which IDs came from a particular browser.
public struct BookmarkMerge: Sendable {
    public private(set) var roots: [BookmarkNode]
    public private(set) var kept = Set<String>()
    public private(set) var added = 0
    public private(set) var already = 0
    public private(set) var ids = [UUID]()
    public private(set) var becameTop = false

    public init(existing: [BookmarkNode], incoming: [BookmarkNode], from name: String,
                top: String?, replacing: Set<UUID> = [], trackingIDs: Bool,
                check: () throws -> Void = {}) throws {
        try check()
        var output = replacing.isEmpty ? existing : Self.removing(replacing, from: existing).roots
        roots = []
        if !incoming.isEmpty {
            if output.isEmpty {
                output = incoming
                try note(incoming, trackingIDs: trackingIDs, check: check)
                becameTop = true
            } else {
                // An import made before the source was recorded belongs at
                // the top if at least half of its pages are already there.
                if top == nil {
                    let theirs = try Self.addresses(incoming, check: check)
                    let ours = Set(try Self.addresses(output, check: check))
                    becameTop = !theirs.isEmpty && theirs.lazy.filter(ours.contains).count * 2 >= theirs.count
                }
                if top == name || becameTop {
                    try merge(incoming, into: &output, trackingIDs: trackingIDs, check: check)
                } else {
                    let index = output.firstIndex { $0.isFolder && $0.title == name }
                    var children = index.flatMap { output[$0].children } ?? []
                    try merge(incoming, into: &children, trackingIDs: trackingIDs, check: check)
                    if let index {
                        output[index].children = children
                    } else {
                        let folder = BookmarkNode.folder(name, children)
                        if trackingIDs { ids.append(folder.id) }
                        output.append(folder)
                    }
                }
            }
        }
        kept = Set(try Self.addresses(output, check: check))
        roots = output
        try check()
    }

    /// Remove only known imported items wherever they moved. An imported
    /// folder that now holds a user's own page must keep that page.
    public static func removing(_ ids: Set<UUID>, from roots: [BookmarkNode]) -> (roots: [BookmarkNode], count: Int) {
        var count = 0
        func strip(_ nodes: [BookmarkNode]) -> [BookmarkNode] {
            nodes.compactMap { node in
                if !node.isFolder, ids.contains(node.id) {
                    count += 1
                    return nil
                }
                guard let children = node.children else { return node }
                var copy = node
                copy.children = strip(children)
                if ids.contains(node.id), copy.children?.isEmpty == true { return nil }
                return copy
            }
        }
        let kept = strip(roots)
        return (kept, count)
    }

    private static func addresses(_ roots: [BookmarkNode], check: () throws -> Void) rethrows -> [String] {
        var result = [String]()
        var pending = roots
        var scanned = 0
        while let node = pending.popLast() {
            scanned += 1
            if scanned.isMultiple(of: 256) { try check() }
            if let url = node.url, let canonical = URL(string: url)?.absoluteString { result.append(canonical) }
            if let children = node.children { pending.append(contentsOf: children) }
        }
        return result
    }

    private mutating func note(_ roots: [BookmarkNode], trackingIDs: Bool, check: () throws -> Void) rethrows {
        var pending = Array(roots.reversed())
        var scanned = 0
        while let node = pending.popLast() {
            scanned += 1
            if scanned.isMultiple(of: 256) { try check() }
            if trackingIDs { ids.append(node.id) }
            if !node.isFolder { added += 1 }
            if let children = node.children { pending.append(contentsOf: children.reversed()) }
        }
    }

    // At each level use the first folder of a name. Duplicate addresses
    // count only within that folder, never across the whole tree.
    private mutating func merge(_ incoming: [BookmarkNode], into nodes: inout [BookmarkNode],
                                trackingIDs: Bool, check: () throws -> Void) rethrows {
        var folders = [String: Int]()
        var pages = Set<String>()
        for (index, node) in nodes.enumerated() {
            if index.isMultiple(of: 256) { try check() }
            if let url = node.url { pages.insert(url) }
            else if folders[node.title] == nil { folders[node.title] = index }
        }
        for (index, node) in incoming.enumerated() {
            if index.isMultiple(of: 256) { try check() }
            if let url = node.url {
                guard pages.insert(url).inserted else { already += 1; continue }
                nodes.append(node)
                added += 1
                if trackingIDs { ids.append(node.id) }
            } else if let at = folders[node.title] {
                var children = nodes[at].children ?? []
                try merge(node.children ?? [], into: &children, trackingIDs: trackingIDs, check: check)
                nodes[at].children = children
            } else {
                folders[node.title] = nodes.count
                nodes.append(node)
                try note([node], trackingIDs: trackingIDs, check: check)
            }
        }
    }
}
