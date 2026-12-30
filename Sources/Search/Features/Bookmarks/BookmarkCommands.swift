import BookmarkFormat
import Combine
import Dispatch
import EventDelivery

extension Browser {
    func bookmarkCommands(for bookmarks: Bookmarks) -> BookmarkCommands {
        BookmarkCommands(bookmarks: bookmarks, questions: windows.questions)
    }
}

/// Capture the library the person is editing before asking. Changing
/// profiles while the sheet is up cannot redirect an answer to another
/// library. The bookmark model itself needs no window or alert.
@MainActor
struct BookmarkCommands {
    let bookmarks: Bookmarks
    let questions: WindowQuestions
    var replies: OneShotSubscriptions { questions.replies }

    func newFolder(in parent: Bookmark.ID?) -> AnyPublisher<Bookmark.ID, Never> {
        questions.name("New Folder", placeholder: "Folder name", confirm: "Make")
            .map { [bookmarks] name in bookmarks.insert(.folder(name, []), into: parent).id }
            .eraseToAnyPublisher()
    }

    func addFolder(in parent: Bookmark.ID?) {
        replies.observe(newFolder(in: parent)) { $0.sink { _ in } }
    }

    func newBookmark(title: String = "", address: String = "", invalid: Bool = false) -> AnyPublisher<Bookmark, Never> {
        questions.newBookmark(title: title, address: address, invalid: invalid)
            .receive(on: DispatchQueue.main)
            .flatMap { name, address -> AnyPublisher<Bookmark, Never> in
                if let saved = bookmarks.add(address: address, title: name) {
                    return Just(saved).eraseToAnyPublisher()
                }
                return newBookmark(title: name, address: address, invalid: true)
            }.eraseToAnyPublisher()
    }

    func remove(_ node: Bookmark) {
        guard node.isFolder, let kids = node.children, !kids.isEmpty else { return bookmarks.remove(node.id) }
        let count = Bookmarks.count(kids)
        let detail = switch count {
        case 0: "The empty folders in it go too."
        case 1: "The bookmark in it goes too."
        default: "The \(count) bookmarks in it go too."
        }
        let choice = questions.sure("Remove \u{201C}\(node.title)\u{201D}?", detail: detail, confirm: "Remove")
        replies.observe(choice) { answer in
            answer.sink { [bookmarks] in bookmarks.remove(node.id) }
        }
    }

    func rename(_ node: Bookmark) {
        let name = node.isFolder
            ? questions.name("Rename Folder", placeholder: node.title, initial: node.title, confirm: "Rename")
            : questions.name("Rename Bookmark", detail: "Without a name, the bookmarks bar shows its icon alone.",
                             placeholder: node.label, initial: node.title, confirm: "Rename", empty: true)
        replies.observe(name) { result in
            result.sink { [bookmarks] in bookmarks.update(node.id, title: $0, url: nil) }
        }
    }

    func editAddress(_ node: Bookmark, typed: String? = nil) {
        guard let current = node.url else { return }
        let detail = typed.map { "Search can\u{2019}t open \u{201C}\($0)\u{201D} as a page. Cancel keeps the address the bookmark has." }
        let input = questions.name("Edit Address", detail: detail, placeholder: "https://example.com",
                                   initial: typed ?? current, confirm: "Save")
        replies.observe(input) { result in
            result.sink { typed in
                guard let url = Address.url(from: typed) else {
                    DispatchQueue.main.async { editAddress(node, typed: typed) }
                    return
                }
                bookmarks.update(node.id, title: nil, url: url.absoluteString)
            }
        }
    }
}
