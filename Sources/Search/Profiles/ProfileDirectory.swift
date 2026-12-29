import Combine
import WebKit

/// The mutable map of spaces belongs to one app. WebKit and history
/// consult the same ownership rule before opening anything. A profile's
/// home is a UI choice. Promoting a signed-out space cannot sign it in.
@MainActor
final class ProfileDirectory {
    let websites: WebsiteStores
    let libraries: ProfileLibraries
    let rows: SpaceRows
    private let storage: any ProfileStorage & SpaceStorage
    private let deletion: any ProfileDeleting
    private let updates = PassthroughSubject<[Space], Never>()
    private var catalogue: AnyCancellable?
    var changeForwarding: AnyCancellable?

    var changes: AnyPublisher<[Space], Never> { updates.eraseToAnyPublisher() }
    var current = Space.firstID
    private(set) lazy var profiles = makeProfiles()
    lazy var known = index(rows.all)

    init(websites: WebsiteStores, libraries: ProfileLibraries, storage: any ProfileStorage & SpaceStorage,
         deletion: any ProfileDeleting) {
        self.websites = websites
        self.libraries = libraries
        self.storage = storage
        self.deletion = deletion
        rows = SpaceRows(storage: storage)
    }

    private func makeProfiles() -> Profiles {
        let profiles = Profiles(storage: storage, deletion: deletion)
        catalogue = profiles.changes.sink { [weak self] edit in
            guard let self else { return }
            rows.invalidate()
            // Add the home only after the profile file has been written.
            if case .added(let home) = edit { replace(allSpaces() + [home]) }
        }
        return profiles
    }

    private func index(_ spaces: [Space]) -> [UUID: Space] {
        Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// A migration must see the current files even when a window already has a row cached.
    var spaceFiles: any SpaceReading { storage }
    func allSpaces() -> [Space] { storage.loadLayout().all }

    func spaces(of profile: UUID) -> [Space] { storage.loadLayout().spaces(for: profile) }

    /// Restore, import and synchronization have a full list. A window
    /// editing its own profile must preserve all sibling profiles.
    @discardableResult
    func replace(_ spaces: [Space]) -> Bool {
        guard storage.saveSpaces(spaces) else { return false }
        known = index(spaces)
        rows.invalidate()
        updates.send(spaces)
        return true
    }

    @discardableResult
    func save(_ spaces: [Space], profile: UUID) -> Bool {
        let mine = spaces.map { original in
            var space = original
            space.profile = profile == Profile.personalID ? nil : profile
            return space
        }
        return replace(storage.loadLayout().all.filter { $0.profileID != profile } + mine)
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
        for space in storage.loadLayout().all where ownsStore(space.id) {
            history(for: space.id).takeAll(from: libraries.history(.profile(space.profileID)))
        }
    }
}
