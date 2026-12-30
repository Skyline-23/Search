import BookmarkFormat
import CryptoKit
import Foundation

/// Local state only. The normal record cache can already contain our next
/// upload. Only fetched data and acknowledged saves belong in this copy.
public struct BookmarkSync: Codable, Equatable, Sendable {
    public var agreed: [String: Data]
    public var waiting: [String: Change] = [:]
    /// `agreed` came from a Search from before it was kept, with an edit
    /// still to go up: it may hold bookmarks iCloud never had, so nothing
    /// missing from the next list that comes is taken as deleted.
    public var unsure: Bool?
    /// Some parts of our last upload are in iCloud and others not yet. Saves
    /// are refused one record at a time, so iCloud can hold one device's
    /// first part beside another's second, and a bookmark each had cut into
    /// the other part is in neither: nothing missing from what comes then is
    /// taken as deleted.
    public var half: Bool?

    public init(agreed: [String: Data]) {
        self.agreed = agreed
    }

    public static func parts(_ values: [String: Data]) -> [String: Data] {
        values.filter { BookmarkFormat.bookmarksPart($0.key) != nil }
    }

    /// A part of ours is in iCloud. `sending`: the parts as we last wrote
    /// or read them.
    public mutating func saved(_ key: String, _ data: Data, sending: [String: Data]) {
        agreed[key] = data
        half = agreed.count > 1 && agreed != sending ? true : nil
        if agreed.count == 1 { unsure = nil }
    }

    /// Whether the parts already say `roots`, whatever is in two of them for
    /// a moment: taking the second one out before the device that moved it
    /// has sent its other part could leave it in neither.
    public static func says(_ values: [String: Data], _ roots: [BookmarkNode]) -> Bool {
        guard parts(values).count > 1, whole(values), let tree = try? read(values) else { return false }
        func once(_ nodes: [BookmarkNode]) -> [BookmarkNode] { merge(base: [], local: [], remote: nodes, preferLocal: false) }
        return once(tree) == once(roots)
    }

    public enum Failure: Error { case incomplete, backup }

    /// The parts as one tree. A part missing between two is read past
    /// (`whole` says so); only JSON that isn't bookmarks throws.
    public static func read(_ values: [String: Data]) throws -> [BookmarkNode] {
        let parts = BookmarkFormat.bookmarksParts(in: values)
        if parts.isEmpty { return [] }
        guard let data = BookmarkFormat.joinBookmarks(parts.map(\.data)) else { throw Failure.incomplete }
        return try JSONDecoder().decode([BookmarkNode].self, from: data)
    }

    /// Whether the parts follow each other from the first, none missing.
    public static func whole(_ values: [String: Data]) -> Bool {
        BookmarkFormat.bookmarksParts(in: values).enumerated().allSatisfy { BookmarkFormat.bookmarksPart($0.element.key) == $0.offset + 1 }
    }

    public struct Change: Codable, Equatable, Sendable {
        public let key: String
        public let data: Data?
        public let at: Date

        public init(key: String, data: Data?, at: Date) {
            self.key = key
            self.data = data
            self.at = at
        }
    }

    /// One fetched batch is one tree, including any removed trailing parts.
    /// Keep the previous agreement until the caller has safely applied it.
    /// A part missing or unreadable throws, to wait for the rest of it.
    /// `settled`: a whole fetch is over and this is all there is. Then an
    /// unreadable part is left out, and nothing is taken as deleted from a
    /// tree with a hole in it, so bookmarks never stop syncing for good.
    public mutating func receive(_ changes: [Change], local: [BookmarkNode], localDate: Date, settled: Bool = false) throws -> [BookmarkNode] {
        // A kept part that can't be read says nothing: left out, and what is
        // missing without it isn't taken as deleted.
        var incoming = agreed.filter { (try? Self.read([$0.key: $0.value])) != nil }
        var complete = unsure != true && half != true && incoming.count == agreed.count
        let base = try Self.read(incoming)
        for change in changes {
            if settled, let data = change.data, (try? Self.read([change.key: data])) == nil { complete = false; continue }
            incoming[change.key] = change.data
        }
        let remote = try Self.read(incoming)
        if !Self.whole(incoming) {
            guard settled else { throw Failure.incomplete }
            complete = false
        }
        // No device deletes the first part: a list emptied there is `[]`.
        if incoming.isEmpty { complete = false }
        let newest = changes.map(\.at).max() ?? .distantPast
        let result = Self.merge(base: base, local: local, remote: remote, preferLocal: localDate > newest, complete: complete)
        agreed = incoming
        if !changes.isEmpty { unsure = nil; half = nil }
        return result
    }

    private struct Entry: Equatable {
        var node: BookmarkNode
        var parent: UUID?
    }

    /// Keep a folder's placement separate from edits to its contents.
    private struct Tree {
        var entries: [UUID: Entry] = [:]
        var children: [UUID?: [UUID]] = [:]
        var order: [UUID] = []

        init(_ roots: [BookmarkNode]) { visit(roots, in: nil) }

        private mutating func visit(_ nodes: [BookmarkNode], in parent: UUID?) {
            for var node in nodes {
                let kids = node.children
                // The same folder twice is one, with what both hold.
                guard entries[node.id] == nil else {
                    if let kids, entries[node.id]?.node.url == nil { visit(kids, in: node.id) }
                    continue
                }
                node.children = nil
                entries[node.id] = Entry(node: node, parent: parent)
                children[parent, default: []].append(node.id)
                order.append(node.id)
                if let kids { visit(kids, in: node.id) }
            }
        }
    }

    /// Two different bookmarks here under one id: the second gets one of its
    /// own, worked out from what it is, so two devices with the same list
    /// give it the same one. The same bookmark twice is left to `Tree`. For
    /// this device's list only: in the records, a bookmark can be in two
    /// parts for a moment, as it was and as it is.
    public static func distinct(_ roots: [BookmarkNode]) -> [BookmarkNode] {
        var seen: [UUID: String?] = [:]
        func walk(_ nodes: [BookmarkNode]) -> [BookmarkNode] {
            nodes.map { node in
                var node = node
                var salt = 0
                while let had = seen[node.id], had != node.url {
                    let hash = SHA256.hash(data: Data("\(node.id.uuidString) \(node.url ?? "folder") \(salt)".utf8))
                    node.id = hash.withUnsafeBytes { NSUUID(uuidBytes: $0.bindMemory(to: UInt8.self).baseAddress!) as UUID }
                    salt += 1
                }
                if seen[node.id] == nil { seen[node.id] = .some(node.url) }
                if let kids = node.children { node.children = walk(kids) }
                return node
            }
        }
        return walk(roots)
    }

    /// First contact and recovery have no evidence of deletions. Match
    /// imported sites by address on first contact only.
    public static func join(_ cloud: [BookmarkNode], _ mine: [BookmarkNode], importing: Bool = false) -> [BookmarkNode] {
        let known = Tree(cloud)
        let urls = Set(known.entries.values.compactMap { $0.node.url })
        func filter(_ nodes: [BookmarkNode]) -> [BookmarkNode] {
            nodes.compactMap { node in
                if let url = node.url {
                    return known.entries[node.id] == nil && urls.contains(url) ? nil : node
                }
                var folder = node
                let children = filter(node.children ?? [])
                if children.isEmpty, node.children?.isEmpty == false, known.entries[node.id] == nil { return nil }
                folder.children = children
                return folder
            }
        }
        return merge(base: [], local: importing ? filter(mine) : mine, remote: cloud, preferLocal: false)
    }

    /// Whether `tree` is far likelier a list that didn't read, or an old
    /// one, than bookmarks deleted one after another since `base`: nothing
    /// of `base` is left in it (when it held more than one thing: the only
    /// bookmark deleted is a deletion), or at least three sites and half of them
    /// are gone. Counted in sites, so a folder gone with all it held
    /// counts for what it held. Fewer gone are deletions, whatever was
    /// added beside them: another Mac in use for a day does both.
    public static func wiped(_ base: [BookmarkNode], in tree: [BookmarkNode]) -> Bool {
        wiped(Tree(base), in: Tree(tree))
    }

    private static func wiped(_ before: Tree, in now: Tree) -> Bool {
        if (before.children[nil] ?? []).count > 1, before.order.allSatisfy({ now.entries[$0] == nil }) { return true }
        let sites = before.order.filter { before.entries[$0]?.node.url != nil }
        let gone = sites.filter { now.entries[$0] == nil }.count
        return gone >= 3 && gone * 2 >= sites.count
    }

    /// `complete`: `remote` is the whole of the other side's tree, so what
    /// isn't in it was deleted there.
    public static func merge(base: [BookmarkNode], local: [BookmarkNode], remote: [BookmarkNode], preferLocal: Bool, complete: Bool = true) -> [BookmarkNode] {
        if local == remote { return local }
        let local = distinct(local)
        let before = Tree(base), here = Tree(local), there = Tree(remote)
        // Older phones can send a new site as the entire tree. Do not
        // interpret a replacement like that as a series of removals.
        let suspicious = !complete || wiped(before, in: there)
        let (first, second) = preferLocal ? (here, there) : (there, here)
        var chosen: [UUID: Entry] = [:]
        for id in first.order + second.order where chosen[id] == nil {
            let old = before.entries[id]
            switch (first.entries[id], second.entries[id]) {
            case (var a?, let b?):
                if let old {
                    if a.parent == old.parent { a.parent = b.parent }
                    if a.node.title == old.node.title { a.node.title = b.node.title }
                    if a.node.url == old.node.url { a.node.url = b.node.url }
                }
                chosen[id] = a
            case (let one?, nil), (nil, let one?):
                // An unchanged agreed item missing on one side was deleted.
                // Keep additions, edits and moves concurrent with a deletion.
                if old != one || (suspicious && there.entries[id] == nil) { chosen[id] = one }
            default: break
            }
        }

        var placed = Set<UUID>()
        func build(_ id: UUID) -> BookmarkNode? {
            guard var node = chosen[id]?.node, placed.insert(id).inserted else { return nil }
            if node.url == nil { node.children = children(id) }
            return node
        }
        func children(_ parent: UUID?) -> [BookmarkNode] {
            let a = first.children[parent] ?? [], b = second.children[parent] ?? []
            let order = a == (before.children[parent] ?? []) ? b + a : a + b
            return order.compactMap { id in
                guard chosen[id]?.parent == parent else { return nil }
                return build(id)
            }
        }
        var roots = children(nil)
        // A newly added child of a deleted folder, or conflicting moves
        // that form a cycle, must still be reachable.
        for id in first.order + second.order where !placed.contains(id) {
            if let node = build(id) { roots.append(node) }
        }
        return roots
    }

    /// How many sites of `current` are not in `next`; a folder of its own
    /// that goes counts too. An edit or a move loses nothing.
    public static func lost(_ current: [BookmarkNode], _ next: [BookmarkNode]) -> Int {
        let kept = Tree(next).entries
        return Tree(current).order.filter { kept[$0] == nil }.count
    }
}
