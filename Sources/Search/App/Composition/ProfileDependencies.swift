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
    let downloads: () -> Loot

    func history(of store: WKWebsiteDataStore) -> History {
        owner(store).map(history) ?? mainHistory()
    }

    static func live(for id: UUID) -> Self {
        Self(id: id, profiles: .shared, bookmarks: Profiles.bookmarks(id),
             spaces: { Spaces.read(profile: id) }, mainHistory: { Profiles.history(id) },
             histories: { Spaces.histories(of: id) }, history: Spaces.history(for:), owner: Spaces.owner(of:), downloads: { Loot.of(id) })
    }
}
