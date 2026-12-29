import Foundation

/// One close gesture can retire several tabs. Keep the group and selection
/// information until reopening is resolved.
@MainActor
struct ClosedTabHistory {
    /// Groups that lost their last tab, kept while a tab they held can still
    /// come back with ⌘⇧T: the first one back brings its group back too.
    var groups: [UUID: (group: TabGroup, at: Int)] = [:]
    /// The bulk close under way, whose tabs are remembered
    /// together (see closingTogether).
    var batching: (id: UUID, kind: Browser.CloseKind)?
    /// The last Clear, and the empty tab it left in front: an undo takes
    /// that tab away again while it is still empty.
    var lastClear: (batch: UUID, blank: Tab.ID?)?
}
