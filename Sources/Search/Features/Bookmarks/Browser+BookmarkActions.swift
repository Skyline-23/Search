import Combine
import Foundation

extension Browser {
    /// The full list, for taking things out, in a tab.
    var bookmarking: Bool {
        get { pageTab(.bookmarks) != nil }
        set {
            if newValue {
                if !takenBySpread(.bookmarks) { show(InternalPage(.bookmarks)) }
            } else {
                leaveSpread(.bookmarks)
                putAway(.bookmarks)
            }
        }
    }

    /// The page you are on is kept, wherever it is filed.
    /// The keys back to the address field, as a new tab gives them: from
    /// a new tab's tiles, on Escape (HomeTiles.swift).
    func giveFieldTheKeys() {
        focusRequest += 1
    }

    var pageKept: Bool {
        active?.address.map(bookmarks.contains) ?? false
    }

    /// ⇧⌘B. The page you are on, at the end of the list, and the card off
    /// the button to name it and file it — or the card for it, if it was
    /// kept already. Without the button on screen (the tabs folded away,
    /// or the button taken out in Settings › Buttons under the column)
    /// there is nothing to hang the card from, and a word says what
    /// happened instead (#1496).
    ///
    /// With ⌘T's field up over a page and an address typed into it, that
    /// address is the one kept, not the page under the field (#2210).
    func bookmarkCurrent() {
        if toLittle("bookmarks.add") { return }
        if launching, let url = Address.url(from: typed),
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host()?.isEmpty == false {
            dismiss()
            typing.draft = ""
            bookmark(url, title: url.host() ?? url.absoluteString)
            return
        }
        active.map(bookmark)
    }

    var canBookmarkAllTabs: Bool {
        tabs.contains { $0.isWeb && !$0.shy && !$0.bench }
    }

    /// Take the window's row and profile before asking, so the folder
    /// holds the same pages even if a tab changes while the sheet is open.
    func bookmarkAllTabs(asking: @MainActor (Int, [Bookmark]) -> AnyPublisher<(String, Bookmark.ID?), Never>) {
        let pages = tabs.compactMap { tab -> Bookmark? in
            guard !tab.shy, !tab.bench, let url = tab.address else { return nil }
            return .site(tab.title, url)
        }
        guard !pages.isEmpty else { return }
        let bookmarks = bookmarks
        windows.questions.replies.observe(asking(pages.count, bookmarks.roots)) { choice in
            choice.sink { name, folder in
                bookmarks.insert(.folder(name, pages), into: folder)
            }
        }
    }

    /// One tab's page, as ⇧⌘B does for the tab in front: from the tab's
    /// right-click menu and the page's, with Settings › Bookmarks from the
    /// right-click menu on. The card names it and files it whichever tab it is.
    func bookmark(_ tab: Tab) {
        guard let url = tab.address else { return }
        bookmark(url, title: tab.title)
    }

    private func bookmark(_ url: URL, title: String) {
        guard let (id, said) = file(url, title: title) else { return }
        guard !folded, !prefs.hidesBookmarksDoor else { return announce(said) }
        bookmarkCard = id
        bookmarksOpen = true
    }

    /// A small window's page kept, where there is no card to show it on
    /// (#2548): what to say there.
    func bookmarkWithoutCard(_ tab: Tab) -> String? {
        guard let url = tab.address else { return nil }
        return file(url, title: tab.title)?.said
    }

    /// The bookmark for a place, made if new, and what to say of it.
    private func file(_ url: URL, title: String) -> (id: Bookmark.ID, said: String)? {
        let kept = bookmarks.bookmark(for: url)
        guard let id = (kept ?? bookmarks.add(url, title: title))?.id else { return nil }
        // A new one goes into the folder picked last on the card, not the
        // top level every time. One kept before stays where it is.
        let folder = kept == nil ? bookmarks.lastFolder : nil
        if let folder { bookmarks.move(id, into: folder) }
        let name = folder.flatMap { bookmarks.bookmark($0)?.title }
        return (id, kept == nil ? name.map { "Bookmarked in \($0)" } ?? "Bookmarked" : "Already a bookmark")
    }

    /// The button: the list, never a card left from before.
    func toggleBookmarks() {
        if !bookmarksOpen { bookmarkCard = nil }
        bookmarksOpen.toggle()
    }

    /// Right-click or double-click on the bookmark button: put away its
    /// dropdown and open the full Bookmarks tab (idea 1007).
    func openBookmarksTab() {
        bookmarksOpen = false
        bookmarkCard = nil
        bookmarking = true
    }
}
