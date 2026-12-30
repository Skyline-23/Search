import SwiftUI

/// Menu and page shortcuts carry values. Only the window receiving the
/// keystroke supplies a browser, after its focus and modal checks.
enum ShortcutAction: Hashable, Sendable {
    case settings, welcome, passwords
    case newWindow, newTab, newPrivateTab, reopen, openAddress, openFile, closeTab
    case closeWindow, importData, exportSpaces, exportBookmarks, exportHistory, share
    case savePage, exportPDF, printPage, stopAgent
    case pasteMatchingStyle, find, findNext, findPrevious, copyCleanLink
    case sidebar, foldTabBar, toolbar, toggleAppearance, floatingSidebar, extensions
    case foldGroups, unfoldGroups, reload, reloadOrigin, clearSiteAndReload, reader
    case floatVideo, alwaysOnTop, sitePanel, toggleDusk, duskPause, summarize
    case askAboutPage, capture, hideElements, hiddenElements, styleSite, zoomIn
    case zoomOut, resetZoom, inspector, console, inspectElement, developerMode
    case back, forward, backHistory, forwardHistory, nextTab, recentTabs, previousTab
    case visitedBack, visitedForward, searchTabs, splitView, addPane, focusLeftPane
    case focusRightPane, focusOtherPane, swapSplit, separateSplit, pinTab, pinRow
    case pinHome, renameTab, duplicate, copyAddress, copyMarkdown, pasteAndGo
    case closeOthers, closeBelow, closeAbove, sleepTab, mute
    case addBookmark, showBookmarks, bookmarksBar
    case showHistory, downloads, downloadsPanel, archive, clearData
    case space(Int), nextSpace, previousSpace
    case profile(Int), nextProfile, previousProfile

    @MainActor func run(_ browser: Browser) {
        switch self {
        case .settings: browser.tuning = true
        case .welcome: browser.welcoming = true
        case .passwords: browser.managing = true
        case .newWindow: browser.windows.newWindow()
        case .newTab: browser.launch()
        case .newPrivateTab: browser.newShyTab()
        case .reopen: browser.reopen()
        case .openAddress: browser.edit()
        case .openFile: browser.openFile()
        case .closeTab: browser.closeFront()
        case .closeWindow: browser.closeWindow()
        case .importData: browser.bringingIn = ""
        case .exportSpaces: browser.exportSpaces()
        case .exportBookmarks: browser.exportBookmarks()
        case .exportHistory: browser.exportHistory()
        case .share: browser.share()
        case .savePage: browser.savePage()
        case .exportPDF: browser.exportPDF()
        case .printPage: browser.printPage()
        case .stopAgent: browser.automation.agents.stopSession()
        case .pasteMatchingStyle: Browser.pasteMatchingStyle()
        case .find: browser.openFind()
        case .findNext: browser.look(forward: true)
        case .findPrevious: browser.look(forward: false)
        case .copyCleanLink: browser.copyCleanLink()
        case .sidebar: browser.toggleSidebar()
        case .foldTabBar: browser.toggleFold()
        case .toolbar: browser.prefs.toggleToolbar()
        case .toggleAppearance: browser.prefs.toggleLook()
        case .floatingSidebar: browser.toggleFloatingSidebar()
        case .extensions: browser.toggleExtensionsMenu()
        case .foldGroups: browser.foldAllGroups(true)
        case .unfoldGroups: browser.foldAllGroups(false)
        case .reload: browser.reload()
        case .reloadOrigin: browser.reload(fromOrigin: true)
        case .clearSiteAndReload: browser.clearSiteAndReload()
        case .reader: browser.toggleReader()
        case .floatVideo: browser.toggleFloat()
        case .alwaysOnTop: browser.toggleAlwaysOnTop()
        case .sitePanel: browser.toggleSitePanel()
        case .toggleDusk: browser.toggleDusk()
        case .duskPause: browser.pauseDusk()
        case .summarize: browser.summarizePage()
        case .askAboutPage: browser.askAboutPage()
        case .capture: browser.toggleSnap()
        case .hideElements: browser.toggleHiding()
        case .hiddenElements: browser.reviewing.toggle()
        case .styleSite: browser.editSiteStyle()
        case .zoomIn: browser.zoom(by: 1.1)
        case .zoomOut: browser.zoom(by: 1 / 1.1)
        case .resetZoom: browser.resetZoom()
        case .inspector: browser.toggleInspector()
        case .console: browser.showConsole()
        case .inspectElement: browser.inspectElement()
        case .developerMode: browser.toggleDeveloperMode()
        case .back: browser.back()
        case .forward: browser.forward()
        case .backHistory: Rewind.show(browser, back: true)
        case .forwardHistory: Rewind.show(browser, back: false)
        case .nextTab: browser.step(1)
        case .recentTabs: browser.switchTabs(backwards: false)
        case .previousTab: browser.step(-1)
        case .visitedBack: browser.jumpTab(back: true)
        case .visitedForward: browser.jumpTab(back: false)
        case .searchTabs: browser.searchTabsKey()
        case .splitView:
            guard browser.prefs.splitView else { return }
            browser.splitKey()
        case .addPane:
            guard browser.prefs.splitView else { return }
            browser.addPaneKey()
        case .focusLeftPane:
            guard browser.prefs.splitView else { return }
            browser.focusPane(onLeft: true)
        case .focusRightPane:
            guard browser.prefs.splitView else { return }
            browser.focusPane(onLeft: false)
        case .focusOtherPane:
            guard browser.prefs.splitView else { return }
            browser.focusOtherPane()
        case .swapSplit:
            guard browser.prefs.splitView else { return }
            browser.swapSplit()
        case .separateSplit:
            guard browser.prefs.splitView, let tab = browser.active else { return }
            browser.detachSplit(tab)
        case .pinTab:
            guard let tab = browser.active else { return }
            if tab.pin != nil { browser.unpin(tab) } else if tab.isWeb { browser.pin(tab) }
        case .pinRow:
            guard let tab = browser.active else { return }
            if tab.pin != nil { browser.unpin(tab) } else if tab.isWeb { browser.pin(tab, listed: browser.prefs.showsPinRows) }
        case .pinHome: if let tab = browser.active, tab.awayFromPin { browser.goHome(tab) }
        case .renameTab: if let tab = browser.active { browser.beginTabRename(tab) }
        case .duplicate: browser.duplicate()
        case .copyAddress: browser.copyAddress()
        case .copyMarkdown: browser.copyMarkdownLink()
        case .pasteAndGo: browser.pasteAndGo()
        case .closeOthers: if let tab = browser.active { browser.closeOthers(but: tab) }
        case .closeBelow: if let tab = browser.active { browser.closeTabsBelow(tab) }
        case .closeAbove: if let tab = browser.active { browser.closeTabsAbove(tab) }
        case .sleepTab: browser.sleepFront()
        case .mute: browser.pauseMedia()
        case .addBookmark: browser.bookmarkCurrent()
        case .showBookmarks: browser.bookmarking = true
        case .bookmarksBar: withAnimation(browser.prefs.motion.glide) { browser.prefs.bookmarksBar.toggle() }
        case .showHistory: browser.recalling = true
        case .downloads: browser.showDownloads()
        case .downloadsPanel:
            guard !browser.isPopup else { return }
            browser.toggleDownloadsPanel()
        case .archive: browser.archiving = true
        case .clearData: browser.clearBrowsingData()
        case .space(let number): browser.switchSpace(index: number - 1)
        case .nextSpace: browser.stepSpace(1)
        case .previousSpace: browser.stepSpace(-1)
        case .nextProfile: Profiles.step(1, from: browser)
        case .previousProfile: Profiles.step(-1, from: browser)
        case .profile(let number): Profiles.go(index: number - 1, from: browser)
        }
    }
}
