import Foundation

@MainActor
protocol ProfileCleanup {
    func discardPanels()
    func eraseSpace(_ id: UUID)
    func eraseBackups(_ spaces: [UUID])
    func eraseExtensions(_ profile: UUID)
    func forgetSignIns(_ profile: UUID)
    func eraseClosedTabs(_ profile: UUID)
}

/// Close pages before taking their storage away. Keep the catalogue entry
/// available during teardown so callbacks can still identify the profile.
@MainActor
struct ProfileRemoval: ProfileDeleting {
    let windows: Browsers
    let cleanup: any ProfileCleanup

    func remove(_ id: UUID) {
        guard id != Profile.personalID else { return }
        // Never left without a window: one of Personal's first, if no other
        // profile has one open.
        if windows.all.contains(where: { $0.profileID == id && $0.isOpen }),
           !windows.all.contains(where: { $0.profileID != id && $0.isOpen && !$0.isPopup }) {
            windows.open(profile: Profile.personalID)
        }
        for browser in windows.all where browser.profileID == id { windows.discard(browser) }
        OneWindow.tidy(in: windows)
        cleanup.discardPanels()
        let app = windows.application
        let directory = app.directory
        let all = directory.allSpaces()
        let gone = all.filter { $0.profileID == id }
        directory.replace(all.filter { $0.profileID != id })
        for space in gone {
            cleanup.eraseSpace(space.id)
            windows.pins.forget(space.id)
            // A space with sign-ins of its own has a store of its own.
            if space.sharesSignIns != true { directory.eraseSpace(space.id) }
        }
        windows.pins.forgetShared(of: id)
        // Their tabs and pins as Backups kept them go too.
        cleanup.eraseBackups(gone.map(\.id))
        cleanup.eraseExtensions(id)
        directory.websites.eraseProfile(id)
        cleanup.forgetSignIns(id)
        directory.libraries.retire(profile: id)
        cleanup.eraseClosedTabs(id)
        app.fetches.retire(profile: id)
        app.defaults.removeObject(forKey: "space.current.\(id.uuidString)")
    }
}
