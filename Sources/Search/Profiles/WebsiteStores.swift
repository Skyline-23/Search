import WebKit

/// WebKit's data stores are identity-sensitive. A parked tab and a fresh
/// window need the same object. Private browsing stores never enter this map.
@MainActor
final class WebsiteStores {
    private let personal: () -> WKWebsiteDataStore
    private let create: (UUID) -> WKWebsiteDataStore
    private let attach: (WKWebsiteDataStore, UUID) -> Void
    private let isPersonal: (UUID) -> Bool
    private let wipe: (WKWebsiteDataStore, UUID) -> Void
    private let erase: (WKWebsiteDataStore?, UUID) -> Void
    private var profiles = [UUID: WKWebsiteDataStore]()
    private var spaces = [UUID: WKWebsiteDataStore]()

    init(personal: @escaping () -> WKWebsiteDataStore, create: @escaping (UUID) -> WKWebsiteDataStore,
         attach: @escaping (WKWebsiteDataStore, UUID) -> Void,
         isPersonal: @escaping (UUID) -> Bool, wipe: @escaping (WKWebsiteDataStore, UUID) -> Void,
         erase: @escaping (WKWebsiteDataStore?, UUID) -> Void) {
        self.personal = personal
        self.create = create
        self.attach = attach
        self.isPersonal = isPersonal
        self.wipe = wipe
        self.erase = erase
    }

    var all: [WKWebsiteDataStore] { [personal()] + profiles.values + spaces.values }

    func profile(_ id: UUID) -> WKWebsiteDataStore {
        if id == Profile.personalID {
            let store = personal()
            attach(store, id)
            return store
        }
        if let made = profiles[id] { return made }
        let store = create(id)
        attach(store, id)
        profiles[id] = store
        return store
    }

    func own(_ id: UUID, profile: UUID) -> WKWebsiteDataStore {
        if let made = spaces[id] { return made }
        let store = create(id)
        attach(store, profile)
        spaces[id] = store
        return store
    }

    /// A test run's Personal store can come back as another instance.
    func profile(of store: WKWebsiteDataStore, known: () -> [Profile]) -> UUID? {
        guard store.isPersistent else { return nil }
        guard let id = store.identifier else { return Profile.personalID }
        if isPersonal(id) { return Profile.personalID }
        if let found = profiles.first(where: { $0.value === store }) { return found.key }
        return known().first { $0.id == id }?.id
    }

    func owner(of store: WKWebsiteDataStore) -> UUID? {
        spaces.first { $0.value === store }?.key
    }

    func opened(where includes: (UUID) -> Bool) -> [(id: UUID, store: WKWebsiteDataStore)] {
        spaces.compactMap { id, store in includes(id) ? (id, store) : nil }
    }

    /// Signing back in clears the old store, keeping the object available
    /// for a future sign-out. Deletion also schedules its removal on disk.
    func clearSpace(_ id: UUID, profile: UUID) {
        guard id != Space.firstID else { return }
        wipe(own(id, profile: profile), id)
    }

    func eraseSpace(_ id: UUID, profile: UUID) {
        guard id != Space.firstID else { return }
        let store = own(id, profile: profile)
        spaces[id] = nil
        erase(store, id)
    }

    func eraseProfile(_ id: UUID) {
        guard id != Profile.personalID else { return }
        erase(profiles.removeValue(forKey: id), id)
    }
}
