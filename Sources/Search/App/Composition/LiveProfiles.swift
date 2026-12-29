import WebKit

extension Profiles {
    static var shared: Profiles { Shared.directory.profiles }

    // Process entry points used by app commands, sync and WebKit.
    // Windows and tabs receive their directory when they are made.
    static func store(_ id: UUID) -> WKWebsiteDataStore { Shared.directory.websites.profile(id) }
    static func profile(of store: WKWebsiteDataStore) -> UUID? { Shared.directory.profile(of: store) }
    static func history(_ id: UUID) -> History { Shared.directory.libraries.history(.profile(id)) }
    static func bookmarks(_ id: UUID) -> Bookmarks { Shared.directory.libraries.bookmarks(id) }
}

/// Resolve windows only when closing a profile. Reading the catalogue at
/// launch must not create a window, load its history or start its services.
@MainActor
struct AppProfileDeletion: ProfileDeleting {
    func remove(_ id: UUID) {
        ProfileRemoval(windows: Shared.windows, cleanup: LiveProfileCleanup()).remove(id)
    }
}

@MainActor
private struct LiveProfileCleanup: ProfileCleanup {
    func discardPanels() { Shared.windows.pageServices.panels.forgetKept() }

    func eraseSpace(_ id: UUID) {
        Session.erase(space: id, .forGood)
        Shared.windows.twins.forget(id)
    }

    func eraseBackups(_ spaces: [UUID]) { Backups.forget(spaces: spaces) }

    func eraseExtensions(_ profile: UUID) {
        if #available(macOS 15.4, *) { Shared.windows.pageServices.extensions.forget(profile) }
    }

    func forgetSignIns(_ profile: UUID) { Shared.sessions.sharing.forget(profile: profile) }

    func eraseClosedTabs(_ profile: UUID) {
        Archive.forget(profile: profile)
        ClosedWindows.forget(profileID: profile)
    }
}
