import WebKit

/// Resolve windows only when closing a profile. Reading the catalogue at
/// launch must not create a window, load its history or start its services.
@MainActor
final class AppProfileDeletion: ProfileDeleting {
    weak var windows: Browsers?

    func remove(_ id: UUID) {
        guard let windows else { return }
        ProfileRemoval(windows: windows, cleanup: LiveProfileCleanup(windows: windows)).remove(id)
    }
}

@MainActor
private struct LiveProfileCleanup: ProfileCleanup {
    let windows: Browsers

    func discardPanels() { windows.pageServices.panels.forgetKept() }

    func eraseSpace(_ id: UUID) {
        windows.sessions.erase(id, .forGood)
        windows.twins.forget(id)
    }

    func eraseBackups(_ spaces: [UUID]) { windows.journals.backups.forget(spaces: spaces) }

    func eraseExtensions(_ profile: UUID) {
        if #available(macOS 15.4, *) { windows.pageServices.extensions.forget(profile) }
    }

    func forgetSignIns(_ profile: UUID) { windows.pageServices.sessions.sharing.forget(profile: profile) }

    func eraseClosedTabs(_ profile: UUID) {
        windows.journals.forgetArchive(profile: profile)
        windows.journals.closed.forget(profileID: profile)
    }
}
