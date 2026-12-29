import SwiftUI

extension Browser {
    /// The page the copy keys are about: a peek, while it is over the page
    /// (#2062), else the tab in front.
    var tabInFront: Tab? { (peekInFront ? peekTab : nil) ?? active }

    var copyAddressUsesSelection: Bool {
        prefs.copiesSelectedTabAddresses && selectedTabLinkCount > 1
    }

    /// ⌘⇧C copies the address in front, or the selected tabs' addresses
    /// when enabled. From a tab's right-click menu, copy that tab's address
    /// without bringing it forward (#2061).
    func copyAddress(of tab: Tab? = nil, to destination: NSPasteboard? = nil) {
        let board = destination ?? pageServices.clipboard.board
        if tab == nil, copyAddressUsesSelection {
            copySelectedTabLinks(to: board)
            return
        }
        guard let url = (tab ?? tabInFront)?.address else { return }
        board.clearContents()
        board.setString(url.absoluteString, forType: .string)
        announce("Address copied")
    }

    /// Edit › Paste and Match Style: the clipboard as plain text, in the
    /// field or page being typed in (idea 814), as ⇧⌘V there already does.
    static func pasteMatchingStyle() {
        NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil)
    }

    /// ⌥⇧⌘C. The address without its tracking parameters (CleanLink).
    func copyCleanLink(of tab: Tab? = nil) {
        if tab == nil, toLittle("edit.copyCleanLink") { return }
        guard let url = (tab ?? tabInFront)?.address else { return }
        CleanLink.copy(url, to: pageServices.clipboard.board)
        announce("Clean link copied")
    }

    static func ownTitle(of tab: Tab) -> String {
        if let name = tab.name, !name.isEmpty { return name }
        if tab.atPinnedPage, let pinTitle = tab.pinTitle, !pinTitle.isEmpty { return pinTitle }
        if !tab.title.isEmpty { return tab.title }
        if let address = tab.address { return Address.pretty(address) }
        return "New Tab"
    }

    /// For pasting into notes and messages that read Markdown: a title that
    /// links, not a bare address to explain in your own words.
    func copyMarkdownLink(of tab: Tab? = nil) {
        guard let tab = tab ?? tabInFront, let url = tab.address else { return }
        let board = pageServices.clipboard.board
        board.clearContents()
        board.setString(Browser.markdownLink(Browser.ownTitle(of: tab), url), forType: .string)
        announce("Link copied")
    }

    /// A page as a Markdown link, its title the text. A backslash first, so
    /// the ones added next aren't doubled; then both brackets, either of
    /// which would end or break the link's text.
    static func markdownLink(_ title: String, _ url: URL) -> String {
        let text = title
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        return "[\(text)](\(url.absoluteString))"
    }

    /// A page's address dragged out of the address bar (#2447): its link,
    /// for a field or the tabs, and a .webloc named after the page, which
    /// is what the Finder keeps. A web address only, never a password in
    /// it, as Copy Address in the downloads list (Keep.address).
    static func draggedLink(_ url: URL?, named name: String) -> NSItemProvider? {
        guard let address = Keep.address(of: url), let link = URL(string: address) else { return nil }
        let provider = NSItemProvider(object: link as NSURL)
        // SwiftUI hands a named provider's types to the Finder as promised
        // files, and the Finder takes those over the link, so the promised
        // file is the .webloc itself. A colon becomes a dash, as in the
        // Finder's own .webloc names. The promise cuts a longer name at 200
        // characters, its ".webloc" too, and past 255 bytes gives a generic
        // name in place of the title, so the title is clipped first.
        var title = String(name.replacingOccurrences(of: ":", with: "-").prefix(193))
        while title.utf16.count > 193 || title.utf8.count > 255 { title.removeLast() }
        provider.suggestedName = title
        provider.registerFileRepresentation(forTypeIdentifier: "com.apple.web-internet-location", fileOptions: [], visibility: .all) { done in
            do {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent("link.webloc")
                try PropertyListSerialization.data(fromPropertyList: ["URL": address], format: .binary, options: 0).write(to: file)
                // Copied by the time this returns: nothing left behind.
                done(file, false, nil)
                try? FileManager.default.removeItem(at: folder)
            } catch {
                done(nil, false, error)
            }
            return nil
        }
        return provider
    }
}
