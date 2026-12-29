import SwiftUI

/// Keep the result type of each section opaque to the row layout.
extension SettingsPanel {
    func rows(_ items: [SettingsItem], searched: Bool) -> some View {
        SettingsRows(panel: self, items: items, searched: searched)
    }

    func pageControl(_ item: SettingsItem) -> some View {
        SettingsPageControl(panel: self, item: item)
    }
}

/// Keep the section switch behind a concrete view boundary. The compiler
/// can otherwise expand every possible control into each surrounding row
/// when it compiles both settings files in a single batch.
private struct SettingsPageControl: View {
    let panel: SettingsPanel
    let item: SettingsItem

    var body: some View {
        switch item.page {
        case .general: panel.generalControl(item.id)
        case .appearance: panel.appearanceControl(item.id)
        case .themes: ThemesPage(prefs: panel.prefs)
        case .tabs: panel.tabsControl(item.id)
        case .browsing: panel.browsingControl(item.id)
        case .spaces: panel.spacesControl(item.id)
        case .passwords, .privacy: panel.keptControl(item.id)
        case .keyboard, .about: panel.otherControl(item.id)
        default: EmptyView()
        }
    }
}

private struct SettingsRows: View {
    let panel: SettingsPanel
    let items: [SettingsItem]
    let searched: Bool

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if index > 0 { Rule() }
            panel.row(item)
            panel.after(item, searched: searched)
        }
    }
}
