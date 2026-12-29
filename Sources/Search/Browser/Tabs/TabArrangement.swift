import Foundation

/// Values only. Undo can outlive the page or the window which made the
/// change, so neither side of a move can keep a Tab or its web view alive.
struct TabArrangement {
    struct Position {
        let id: Tab.ID
        let group: TabGroup.ID?
        let folder: PinFolder.ID?
        let listed: Bool
    }

    let space: UUID
    let active: Tab.ID?
    let row: [Position]
    let groups: [TabGroup]
    let folders: [PinFolder]
    let splits: [TabSplit]

    @MainActor
    init(_ browser: Browser) {
        space = browser.spaceID
        active = browser.activeID
        row = browser.tabs.map { Position(id: $0.id, group: $0.groupID, folder: $0.pinFolder, listed: $0.listed) }
        groups = browser.tabGroups
        folders = browser.pinFolders
        splits = browser.splits
    }

    /// Compare precisely the details that invalidate ⌘Z. Titles, a pin's
    /// presentation and a selection alone do not change a row's structure.
    /// A split's focus and divider positions do (#2399).
    @MainActor
    func matches(_ browser: Browser) -> Bool {
        guard space == browser.spaceID, row.count == browser.tabs.count,
              splits == browser.splits else { return false }
        guard row.elementsEqual(browser.tabs, by: {
            $0.id == $1.id && $0.group == $1.groupID && $0.folder == $1.pinFolder
        }) else { return false }
        guard groups.elementsEqual(browser.tabGroups, by: {
            $0.id == $1.id && $0.collapsed == $1.collapsed
        }) else { return false }
        return folders.elementsEqual(browser.pinFolders, by: {
            $0.id == $1.id && $0.parent == $1.parent && $0.afterPin == $1.afterPin
        })
    }

    /// Restore surviving tabs in the old order, followed by any tabs
    /// created by the operation itself, in their current order.
    @MainActor
    func restore(in browser: Browser, restoringSplit: Bool) {
        if !browser.privateWindow { browser.windows.pins.setFolders(space, folders, from: browser) }
        browser.tabGroups = groups
        var restored = [Tab]()
        restored.reserveCapacity(browser.tabs.count)
        for position in row {
            guard let tab = browser.visibleTab(position.id) else { continue }
            tab.groupID = position.group
            tab.pinFolder = position.folder
            if restoringSplit { tab.listed = position.listed }
            restored.append(tab)
        }
        if restored.count != browser.tabs.count {
            let known = Set(restored.map(\.id))
            restored.append(contentsOf: browser.tabs.filter { !known.contains($0.id) })
        }
        browser.rearrangeTabs(restored)
        browser.restoreSplits(splits)
        if restoringSplit, let active, browser.visibleTab(active) != nil { browser.activeID = active }
    }
}
