/// Between spaces, reuse the loose row at the old selection for the
/// new one. Neighbours then keep their relative positions even when the
/// two lists are scrolled to very different indices. This is a mapping
/// of presentation slots only. Tab order and identities never change.
public struct ColumnRowHandoff: Sendable {
    private let leaving: Int
    private let arriving: Int
    private let start: Int
    private let tail: Int

    public init(leaving: Int, arriving: Int, from: Int?, to: Int?) {
        self.leaving = max(0, leaving)
        self.arriving = max(0, arriving)
        let size = max(self.leaving, self.arriving)
        // A pin, a group or no selection has no loose row. Retain the
        // original index-based handoff in those cases.
        if let from, let to, from >= 0, from < leaving, to >= 0, to < arriving {
            start = from >= to ? from - to : size - (to - from)
        } else {
            start = 0
        }
        tail = size - start
    }

    /// Rotate the longer list once. Missing slots represent rows the
    /// destination must supply. No two rows can receive the same key.
    public func source(for index: Int) -> Int? {
        guard index >= 0, index < arriving else { return nil }
        let source = index < tail ? start + index : index - tail
        return source < leaving ? source : nil
    }
}
