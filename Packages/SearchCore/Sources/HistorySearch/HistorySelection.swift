/// History checkboxes toggle one page at a time. Shift adds the range
/// from the last anchor and leaves selections outside the range in place.
public struct HistorySelection: Sendable, Equatable {
    public private(set) var keys: Set<String>
    public var anchor: String?

    public init(keys: Set<String> = [], anchor: String? = nil) {
        self.keys = keys
        self.anchor = anchor
    }

    /// A plain or Command click on a checkbox toggles just that key. A
    /// Command click on the rest of the row is a separate open-tab command.
    public mutating func check(_ key: String, in order: [String], shift: Bool) {
        guard let end = order.firstIndex(of: key) else { return }
        guard shift else {
            if !keys.insert(key).inserted { keys.remove(key) }
            anchor = key
            return
        }
        // With no anchor, use the first visible selection. Searching the
        // row order once per selected key made a long range quadratic.
        let start: Int
        if let anchor {
            start = order.firstIndex(of: anchor) ?? end
        } else {
            start = order.firstIndex(where: keys.contains) ?? end
            anchor = order[min(start, end)]
        }
        keys.formUnion(order[min(start, end)...max(start, end)])
    }

    public mutating func selectAll(_ order: [String]) { keys = Set(order) }

    public mutating func keepVisible(_ order: [String]) { keys.formIntersection(order) }
}
