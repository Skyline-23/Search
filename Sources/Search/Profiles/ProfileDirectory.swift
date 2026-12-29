import WebKit

/// The mutable map of spaces belongs to one app. WebKit and history
/// consult the same ownership rule before opening anything. A profile's
/// home is a UI choice. Promoting a signed-out space cannot sign it in.
@MainActor
final class ProfileDirectory {
    let websites: WebsiteStores
    let libraries: ProfileLibraries
    let rows: SpaceRows
    private let catalog: (ProfileDirectory) -> Profiles
    private let load: () -> SpaceLayout
    private let persist: ([Space]) -> Bool
    private let announce: ([Space]) -> Void

    var current = Space.firstID
    private(set) lazy var profiles = catalog(self)
    lazy var known = index(load().all)

    init(websites: WebsiteStores, libraries: ProfileLibraries, profiles: @escaping (ProfileDirectory) -> Profiles,
         load: @escaping () -> SpaceLayout, persist: @escaping ([Space]) -> Bool,
         announce: @escaping ([Space]) -> Void) {
        self.websites = websites
        self.libraries = libraries
        self.catalog = profiles
        self.load = load
        self.persist = persist
        self.announce = announce
        rows = SpaceRows(load: load)
    }

    private func index(_ spaces: [Space]) -> [UUID: Space] {
        Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func allSpaces() -> [Space] { load().all }

    func spaces(of profile: UUID) -> [Space] { load().spaces(for: profile) }

    /// Restore, import and synchronization have a full list. A window
    /// editing its own profile must preserve all sibling profiles.
    func replace(_ spaces: [Space]) {
        guard persist(spaces) else { return }
        known = index(spaces)
        rows.invalidate()
        announce(spaces)
    }

    func save(_ spaces: [Space], profile: UUID) {
        let mine = spaces.map { original in
            var space = original
            space.profile = profile == Profile.personalID ? nil : profile
            return space
        }
        replace(load().all.filter { $0.profileID != profile } + mine)
    }

    func profile(of space: UUID) -> UUID { known[space]?.profileID ?? Profile.personalID }

    func profile(of store: WKWebsiteDataStore) -> UUID? {
        websites.profile(of: store) { profiles.list }
    }

    func ownsStore(_ id: UUID) -> Bool {
        let space = known[id]
        let profile = space?.profileID ?? Profile.personalID
        return !(id == Space.firstID || space?.sharesSignIns == true
                 || (profile != Profile.personalID && space?.sharesSignIns == nil && profiles.profile(profile).home == id))
    }

    func store(for space: UUID) -> WKWebsiteDataStore {
        let profile = profile(of: space)
        return ownsStore(space) ? websites.own(space, profile: profile) : websites.profile(profile)
    }

    /// Only stores already opened are eligible to receive shared cookies.
    /// Never open a space merely to copy a cookie into it (#2383).
    func ownStores(of profile: UUID) -> [(id: UUID, store: WKWebsiteDataStore)] {
        websites.opened { known[$0]?.profileID == profile && ownsStore($0) }
    }

    func stores(of profile: UUID) -> [WKWebsiteDataStore] {
        var result = [websites.profile(profile)]
        var seen = Set(result.map(ObjectIdentifier.init))
        for space in spaces(of: profile) where ownsStore(space.id) {
            let owned = store(for: space.id)
            if seen.insert(ObjectIdentifier(owned)).inserted { result.append(owned) }
        }
        return result
    }

    func history(for space: UUID) -> History {
        let owner: LibraryOwner = ownsStore(space) ? .space(space) : .profile(profile(of: space))
        return libraries.history(owner)
    }

    func histories(of profile: UUID) -> [History] {
        [libraries.history(.profile(profile))] + spaces(of: profile).filter { ownsStore($0.id) }.map { history(for: $0.id) }
    }

    /// A space that starts sharing again loses only its old private history.
    func clearSeparateStore(_ space: UUID) {
        guard space != Space.firstID else { return }
        websites.clearSpace(space, profile: profile(of: space))
        libraries.forgetHistory(of: .space(space))
    }

    func eraseSpace(_ id: UUID) {
        guard id != Space.firstID else { return }
        websites.eraseSpace(id, profile: profile(of: id))
        libraries.forgetHistory(of: .space(id))
    }

    func seedHistories(settings: UserDefaults) {
        guard !settings.bool(forKey: "history.spacesSeeded") else { return }
        settings.set(true, forKey: "history.spacesSeeded")
        for space in load().all where ownsStore(space.id) {
            history(for: space.id).takeAll(from: libraries.history(.profile(space.profileID)))
        }
    }
}
