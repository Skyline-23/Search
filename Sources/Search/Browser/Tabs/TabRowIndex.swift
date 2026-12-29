import Foundation

/// The active row is asked for each group's tabs and both presentations
/// of its pins many times per layout. The same tabs can also appear in a
/// parked row. Only the active row subscribes to membership changes.
@MainActor
final class TabRowIndex {
    @MainActor
    final class Membership {
        private(set) var valid = true
        func invalidate() { valid = false }
    }

    let membership = Membership()
    private(set) var pins: [Tab] = []
    private(set) var groups: [UUID?: [Tab]] = [:]
    private var drawn: (rows: Bool, splitView: Bool, pins: PinRows)?

    init(_ tabs: [Tab], groups: [TabGroup]) {
        let known = Set(groups.map(\.id))
        for tab in tabs {
            tab.indexedIn = membership
            if tab.pin != nil {
                pins.append(tab)
            } else {
                let group = tab.groupID.flatMap { known.contains($0) ? $0 : nil }
                self.groups[group, default: []].append(tab)
            }
        }
    }

    func forgetSplits() { drawn = nil }

    func display(rows: Bool, splits: [TabSplit], splitView: Bool) -> PinRows {
        if let drawn, drawn.rows == rows, drawn.splitView == splitView { return drawn.pins }
        let result = PinRows(pins, rows: rows, splits: splits, splitView: splitView)
        drawn = (rows, splitView, result)
        return result
    }
}

/// Shares the same rule between the selected space and a swipe preview.
/// The folders need all listed members. A whole split gets one square.
@MainActor
struct PinRows {
    private(set) var squares: [Tab] = []
    private(set) var listed: [Tab] = []

    init() {}

    init(_ tabs: [Tab], rows: Bool, splits: [TabSplit], splitView: Bool) {
        for tab in tabs where tab.pin != nil {
            if rows && tab.listed {
                listed.append(tab)
            } else if !splitView || (splits.first { $0.contains(tab.id) }.map { $0.left == tab.id } ?? true) {
                squares.append(tab)
            }
        }
    }
}
