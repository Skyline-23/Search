import Foundation

/// Shared by folder sync and the local iCloud adapter. A sync pass can
/// outlive a window, but must never fall back to another app's profile.
@MainActor
struct SyncLibrary {
    let preferences: Preferences
    let directory: ProfileDirectory
    let pins: PinLibrary
    private let sessions: any SessionRows
    private let twins: Twins
    private weak var windows: Browsers?

    init(windows: Browsers, preferences: Preferences, directory: ProfileDirectory) {
        self.windows = windows
        self.preferences = preferences
        self.directory = directory
        pins = windows.pins
        sessions = windows.sessions
        twins = windows.twins
    }

    var all: [Browser] { windows?.all ?? [] }

    /// A visible row needs the same handoff as a local deletion. With no
    /// window, keep its data until the shorter list was actually saved.
    func remove(_ space: Space, from profile: UUID) {
        guard space.profileID == profile else { return }
        if let browser = all.first(where: {
            $0.profileID == profile && !$0.isPopup && $0.spaces.contains { $0.id == space.id }
        }) {
            browser.deleteSpace(space.id, bySync: true)
            return
        }
        let remaining = directory.spaces(of: profile).filter { $0.id != space.id }
        guard directory.save(remaining, profile: profile) else { return }
        sessions.erase(space.id, .bySync)
        pins.forget(space.id)
        twins.forget(space.id)
        if space.sharesSignIns != true { directory.eraseSpace(space.id) }
    }
}
