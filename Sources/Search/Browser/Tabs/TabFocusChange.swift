import Foundation

/// A split occupies a single position in both navigation histories.
/// Focus changes inside it still update its focused pane, but never leave
/// a card or refresh the sleep timers of the other panes.
struct TabFocusChange: Equatable, Sendable {
    let destination: UUID?
    let departure: UUID?
    let staysInSplit: Bool
    let otherPanes: [UUID]
    let focusIndex: Int?

    init(from old: UUID?, to new: UUID?, splits: [TabSplit]) {
        let source = old.flatMap { id in splits.first { $0.contains(id) } }
        let index = new.flatMap { id in splits.firstIndex { $0.contains(id) } }
        let target = index.map { splits[$0] }
        destination = target?.left ?? new
        focusIndex = target?.focused != new ? index : nil
        staysInSplit = new.map { source?.contains($0) == true } ?? false
        departure = staysInSplit ? nil : source?.left ?? old
        if let old, let source, !staysInSplit {
            otherPanes = source.others(than: old)
        } else {
            otherPanes = []
        }
    }
}
