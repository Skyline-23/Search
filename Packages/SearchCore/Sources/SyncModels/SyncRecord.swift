import Foundation

/// Shared wire encoding. Each client supplies the fields it writes.
/// Unknown values survive a local change to another field on that item.
public enum SyncRecord {
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    public static func encode<T: Encodable>(_ value: T) -> Data? { try? encoder.encode(value) }

    /// What a record holds, for passing through fields unknown to this client.
    public enum Shape: Sendable {
        case device, pins, folders, bookmarks, spaces, settings
    }

    /// JSON as both apps compare it: sorted keys, by one writer, so what was
    /// read and what goes up are alike byte for byte when they say the same.
    public static func canonical(_ data: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
    }

    /// A client's value as it goes up: its own fields as it has them, laid
    /// over the last version written or read, so fields it doesn't know
    /// stay as they were. A pin, a bookmark or a space is matched by id;
    /// a bookmark wherever it now is in the tree.
    public static func outgoing<T: Encodable>(_ value: T, over last: Data?, shape: Shape, fields keys: Set<String>?) -> Data? {
        guard let data = encode(value) else { return nil }
        guard shape != .device, let keys, let last,
              let before = try? JSONSerialization.jsonObject(with: last),
              let mine = try? JSONSerialization.jsonObject(with: data)
        else { return canonical(data) }

        func keep(_ mine: [String: Any], _ before: [String: Any]?) -> [String: Any] {
            var out = mine
            for (key, value) in before ?? [:] where !keys.contains(key) { out[key] = value }
            return out
        }
        func byID(_ list: Any?) -> [String: [String: Any]] {
            var out: [String: [String: Any]] = [:]
            func walk(_ nodes: [[String: Any]]) {
                for node in nodes {
                    if let id = node["id"] as? String { out[id] = node }
                    if shape == .bookmarks, let children = node["children"] as? [[String: Any]] { walk(children) }
                }
            }
            walk(list as? [[String: Any]] ?? [])
            return out
        }
        let merged: Any
        switch shape {
        case .settings:
            merged = keep(mine as? [String: Any] ?? [:], before as? [String: Any])
        case .pins, .folders, .spaces, .bookmarks:
            let old = byID(before)
            func each(_ nodes: [[String: Any]]) -> [[String: Any]] {
                nodes.map { node in
                    var out = keep(node, (node["id"] as? String).flatMap { old[$0] })
                    if shape == .bookmarks, let children = node["children"] as? [[String: Any]] { out["children"] = each(children) }
                    return out
                }
            }
            merged = each(mine as? [[String: Any]] ?? [])
        case .device:
            merged = mine
        }
        guard let out = try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return canonical(data) }
        return out
    }

    public static func decode<T: Decodable>(_ type: T.Type, _ data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}
