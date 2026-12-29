import Foundation

/// The settings panel can disappear while its tab stays open. Drop all three
/// values only when the tab is retired.
@MainActor
struct TabSettings {
    /// What Find a setting held in each Settings tab, for the tab to have
    /// it again when it is gone back to (SettingsPanel.tabID). Not
    /// published: only the panel reads it, as it appears.
    var queries: [UUID: String] = [:]
    /// How far down each Settings tab's sections were read, and which of
    /// their Advanced were open, for the tab to open there again when it is
    /// gone back to: only the tab on screen is drawn, and it came back at
    /// the top of its section (reported by email). Not published either.
    var scrolls: [String: CGFloat] = [:]
    var advanced: [UUID: Set<SettingsPanel.Page>] = [:]

    mutating func forget(_ id: UUID) {
        queries[id] = nil
        advanced[id] = nil
        guard !scrolls.isEmpty else { return }
        for page in SettingsPanel.Page.allCases {
            scrolls[SettingsPanel.scrollKey(tab: id, page: page)] = nil
        }
    }
}
