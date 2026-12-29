import Combine
import WebKit

/// A synchronous operation on the platform store. Keeping these together
/// ensures a store is created, configured and erased in the same domain.
@MainActor
protocol WebsiteDataAccess {
    var personal: WKWebsiteDataStore { get }
    func create(_ id: UUID) -> WKWebsiteDataStore
    func attach(_ store: WKWebsiteDataStore, profile: UUID)
    func isPersonal(_ id: UUID) -> Bool
    func wipe(_ store: WKWebsiteDataStore, id: UUID)
    func erase(_ store: WKWebsiteDataStore?, id: UUID)
}

/// WebKit's data stores are identity-sensitive. A parked tab and a fresh
/// window need the same object. Private browsing stores never enter this map.
@MainActor
final class WebsiteStores {
    private let retiring = PassthroughSubject<Void, Never>()
    var willErase: AnyPublisher<Void, Never> { retiring.eraseToAnyPublisher() }

    private let data: any WebsiteDataAccess
    private var profiles = [UUID: WKWebsiteDataStore]()
    private var spaces = [UUID: WKWebsiteDataStore]()

    init(data: any WebsiteDataAccess) { self.data = data }

    var all: [WKWebsiteDataStore] { [data.personal] + profiles.values + spaces.values }

    func profile(_ id: UUID) -> WKWebsiteDataStore {
        if id == Profile.personalID {
            let store = data.personal
            data.attach(store, profile: id)
            return store
        }
        if let made = profiles[id] { return made }
        let store = data.create(id)
        data.attach(store, profile: id)
        profiles[id] = store
        return store
    }

    func own(_ id: UUID, profile: UUID) -> WKWebsiteDataStore {
        if let made = spaces[id] { return made }
        let store = data.create(id)
        data.attach(store, profile: profile)
        spaces[id] = store
        return store
    }

    /// A test run's Personal store can come back as another instance.
    func profile(of store: WKWebsiteDataStore, known: () -> [Profile]) -> UUID? {
        guard store.isPersistent else { return nil }
        guard let id = store.identifier else { return Profile.personalID }
        if data.isPersonal(id) { return Profile.personalID }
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
        data.wipe(own(id, profile: profile), id: id)
    }

    func eraseSpace(_ id: UUID, profile: UUID) {
        guard id != Space.firstID else { return }
        let store = own(id, profile: profile)
        spaces[id] = nil
        retiring.send(())
        data.erase(store, id: id)
    }

    func eraseProfile(_ id: UUID) {
        guard id != Profile.personalID else { return }
        retiring.send(())
        data.erase(profiles.removeValue(forKey: id), id: id)
    }
}
