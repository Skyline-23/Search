import WebKit

/// The profile identity and bookmark store stay fixed for a window. History
/// follows the current space or the data store of the tab that navigated.
/// Look these up again after sign-in sharing changes, including parked tabs.
@MainActor
struct ProfileDependencies {
    let id: UUID
    let directory: ProfileDirectory
    let bookmarks: Bookmarks

    init(id: UUID, directory: ProfileDirectory) {
        self.id = id
        self.directory = directory
        bookmarks = directory.libraries.bookmarks(id)
    }

    var profiles: Profiles { directory.profiles }

    /// A write invalidates one layout shared by all observing windows.
    /// Restore and sync use fresh reads on the directory itself.
    func spaces() -> [Space] { directory.rows.spaces(for: id) }
    func mainHistory() -> History { directory.libraries.history(.profile(id)) }
    func histories() -> [History] { directory.histories(of: id) }
    func history(_ space: UUID) -> History { directory.history(for: space) }

    func history(of store: WKWebsiteDataStore) -> History {
        guard let space = directory.websites.owner(of: store) else { return mainHistory() }
        return history(space)
    }
}
