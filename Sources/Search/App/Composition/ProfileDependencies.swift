import WebKit

/// The profile identity and bookmark store stay fixed for a window. History
/// follows the current space or the data store of the tab that navigated.
/// Look these up again after sign-in sharing changes, including parked tabs.
@MainActor
struct ProfileDependencies {
    let id: UUID
    let profiles: Profiles
    let bookmarks: Bookmarks
    let spaces: () -> [Space]
    let mainHistory: () -> History
    let histories: () -> [History]
    let history: (UUID) -> History
    let owner: (WKWebsiteDataStore) -> UUID?

    func history(of store: WKWebsiteDataStore) -> History {
        owner(store).map(history) ?? mainHistory()
    }
}
