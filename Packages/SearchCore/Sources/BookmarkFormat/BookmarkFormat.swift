import Foundation

/// The bookmark records exchanged by Search clients.
/// This code only handles the wire format. The caller decides which records
/// are complete and whether a local change can be published.
public enum BookmarkFormat {
    /// What one record's data may hold before the bookmarks go in several:
    /// CloudKit refuses a record over about 1 MB (a Zen import of some
    /// thousand pages was past it, and nothing of it ever went up).
    public static let recordBudget = 700_000

    /// The record of a part of the bookmarks: `bookmarks` is the first, as
    /// ever; the rest are `bookmarks.2`, `bookmarks.3`… (SYNC.md).
    public static func bookmarksKey(_ part: Int) -> String { part <= 1 ? "bookmarks" : "bookmarks.\(part)" }

    /// Which part a record name is, or nil when it isn't one.
    public static func bookmarksPart(_ key: String) -> Int? {
        if key == "bookmarks" { return 1 }
        guard key.hasPrefix("bookmarks."), let part = Int(key.dropFirst("bookmarks.".count)), part >= 2 else { return nil }
        return part
    }

    /// The bookmark parts kept, in order.
    public static func bookmarksParts(in values: [String: Data]) -> [(key: String, data: Data)] {
        values.compactMap { key, data in bookmarksPart(key).map { ($0, key, data) } }
            .sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
    }

    private static func dump(_ object: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// The bookmarks as the records that hold them: one while they fit,
    /// exactly the record there always was. Past the budget they are cut in
    /// order, a folder too big for one carried on in the next part under the
    /// same id and name; each part is a list of bookmarks as the iPhone has
    /// always read (an iPhone that knows only the first sees the first).
    public static func splitBookmarks(_ whole: Data, budget: Int = recordBudget) -> [Data] {
        guard whole.count > budget, let list = try? JSONSerialization.jsonObject(with: whole) as? [[String: Any]] else { return [whole] }
        func size(_ object: Any) -> Int { dump(object)?.count ?? 0 }
        var parts: [[[String: Any]]] = [[]]
        var used = 0
        /// How many of `path`'s folders the part under way already has open
        /// at its end.
        func open(_ path: [[String: Any]]) -> Int {
            var level = parts[parts.count - 1]
            var depth = 0
            for shell in path {
                guard let last = level.last, last["id"] as? String == shell["id"] as? String,
                      let kids = last["children"] as? [[String: Any]] else { break }
                level = kids
                depth += 1
            }
            return depth
        }
        func insert(_ leaf: [String: Any], _ path: ArraySlice<[String: Any]>, into list: inout [[String: Any]]) {
            guard let shell = path.first else { list.append(leaf); return }
            if list.last?["id"] as? String == shell["id"] as? String, list.last?["children"] != nil {
                var last = list.removeLast()
                var kids = last["children"] as? [[String: Any]] ?? []
                last["children"] = nil
                insert(leaf, path.dropFirst(), into: &kids)
                last["children"] = kids
                list.append(last)
            } else {
                var made = shell
                var kids: [[String: Any]] = []
                insert(leaf, path.dropFirst(), into: &kids)
                made["children"] = kids
                list.append(made)
            }
        }
        func place(_ leaf: [String: Any], through path: [[String: Any]]) {
            let shells = { (from: Int) in path[from...].reduce(0) { $0 + size($1) + 16 } }
            var cost = size(leaf) + 1 + shells(open(path))
            if used + cost > budget, used > 0 {
                parts.append([])
                used = 0
                cost = size(leaf) + 1 + shells(0)
            }
            insert(leaf, path[...], into: &parts[parts.count - 1])
            used += cost
        }
        func walk(_ nodes: [[String: Any]], through path: [[String: Any]]) {
            for node in nodes {
                if let kids = node["children"] as? [[String: Any]], !kids.isEmpty {
                    var shell = node
                    shell["children"] = nil
                    walk(kids, through: path + [shell])
                } else {
                    place(node, through: path)
                }
            }
        }
        walk(list, through: [])
        let out = parts.compactMap { dump($0) }
        return out.count == parts.count ? out : [whole]
    }

    /// The parts of the bookmarks, back as the one list they were cut from
    /// (a folder carried on in the next part is one folder again).
    public static func joinBookmarks(_ parts: [Data]) -> Data? {
        guard parts.count > 1 else { return parts.first }
        func merge(_ into: inout [[String: Any]], _ more: [[String: Any]]) {
            for node in more {
                if let id = node["id"] as? String, let kids = node["children"] as? [[String: Any]],
                   let at = into.lastIndex(where: { $0["id"] as? String == id && $0["children"] != nil }) {
                    var host = into[at]
                    var have = host["children"] as? [[String: Any]] ?? []
                    host["children"] = nil
                    into[at]["children"] = nil
                    merge(&have, kids)
                    host["children"] = have
                    into[at] = host
                } else {
                    into.append(node)
                }
            }
        }
        var whole: [[String: Any]] = []
        for part in parts {
            guard let list = try? JSONSerialization.jsonObject(with: part) as? [[String: Any]] else { return nil }
            merge(&whole, list)
        }
        return dump(whole)
    }
}
