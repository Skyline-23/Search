import Foundation

extension Browser {
    /// Settings, in its own tab (see InternalPages.swift). True while the
    /// window has one; set, it is shown or closed.
    var tuning: Bool {
        get { pageTab(.settings) != nil }
        set {
            guard newValue else { leaveSpread(.settings); return putAway(.settings) }
            // With the spaces out, in their place beside the tray instead.
            if takenBySpread(.settings) { settingsFind += 1; return }
            show(InternalPage(.settings, settingsPage.rawValue))
            // Already open: its Find a setting takes the keys again, as it
            // does as Settings first opens (SettingsPanel).
            settingsFind += 1
        }
    }

    /// Switching away keeps the panel's place (#1655). A closed tab's
    /// ID is never used again, even by Reopen Closed Tab.
    func forgetSettings(for id: Tab.ID) {
        settingsQueries[id] = nil
        settingsAdvanced[id] = nil
        guard !settingsScrolls.isEmpty else { return }
        for page in SettingsPanel.Page.allCases {
            settingsScrolls[SettingsPanel.scrollKey(tab: id, page: page)] = nil
        }
    }

    /// The Settings page it opens on next.
    var settingsPage: SettingsPanel.Page {
        get {
            let page = SettingsPanel.Page.named( Store.settings.string(forKey: "settings.page") ?? "") ?? .general
            return page == .ai && !AI.shipped ? .general : page
        }
        set { Store.settings.set(newValue.rawValue, forKey: "settings.page") }
    }
}
