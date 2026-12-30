import Combine
import Foundation

/// A profile and a signed-out space can never address each other's files,
/// even if a copied session happens to reuse an identifier.
enum LibraryOwner: Hashable {
    case profile(UUID)
    case space(UUID)

    var historyFile: String {
        switch self {
        case .profile(Profile.personalID): return "history.json"
        case .profile(let id): return "history-\(id.uuidString).json"
        case .space(let id): return "history-space-\(id.uuidString).json"
        }
    }

    static func bookmarks(_ profile: UUID) -> String {
        profile == Profile.personalID ? "bookmarks.json" : "bookmarks-\(profile.uuidString).json"
    }
}

@MainActor
protocol LibraryFiles {
    func openHistory(_ file: String, removedPages: PassthroughSubject<URL, Never>) -> History
    func openBookmarks(_ file: String, changes: PassthroughSubject<Bookmarks, Never>) -> Bookmarks
    func remove(_ file: String)
}

/// Histories belong to sign-in domains. All spaces of a profile share
/// bookmarks. Removing a space must never retire the profile's files.
@MainActor
final class ProfileLibraries {
    private let saves = PassthroughSubject<Bookmarks, Never>()
    var bookmarkSaves: AnyPublisher<Bookmarks, Never> { saves.eraseToAnyPublisher() }

    private let removals = PassthroughSubject<URL, Never>()
    var removedPages: AnyPublisher<URL, Never> { removals.eraseToAnyPublisher() }

    private let files: any LibraryFiles
    private var histories = [LibraryOwner: History]()
    private var collections = [UUID: Bookmarks]()

    init(files: any LibraryFiles) { self.files = files }

    func history(_ owner: LibraryOwner) -> History {
        if let found = histories[owner] { return found }
        let history = files.openHistory(owner.historyFile, removedPages: removals)
        histories[owner] = history
        return history
    }

    func bookmarks(_ profile: UUID) -> Bookmarks {
        if let found = collections[profile] { return found }
        let list = files.openBookmarks(LibraryOwner.bookmarks(profile), changes: saves)
        collections[profile] = list
        return list
    }

    func forgetHistory(of owner: LibraryOwner) {
        guard owner != .profile(Profile.personalID) else { return }
        if let history = histories.removeValue(forKey: owner) { history.retire() }
        else { files.remove(owner.historyFile) }
    }

    func retire(profile id: UUID) {
        guard id != Profile.personalID else { return }
        forgetHistory(of: .profile(id))
        if let list = collections.removeValue(forKey: id) { list.retire() }
        else { files.remove(LibraryOwner.bookmarks(id)) }
    }

    func flush() {
        for history in histories.values { history.flush() }
    }
}
