import Combine
import Foundation

@MainActor
protocol ProfileStorage {
    func loadProfiles() -> [Profile]
    func saveProfiles(_ profiles: [Profile])
}

/// Deletion must finish while the profile still exists, even if no window
/// is subscribed to the catalogue.
@MainActor
protocol ProfileDeleting {
    func remove(_ id: UUID)
}

/// The ordered catalogue observed by this application. Changes to a
/// profile have no knowledge of files, menus, or window lifetimes.
@MainActor
final class Profiles: ObservableObject {
    /// Every profile, in the order the user put them: Personal first
    /// unless moved (see move). The order is profiles.json's own.
    @Published private(set) var list: [Profile]

    enum Edit {
        case saved
        case added(Space)
    }

    private let storage: any ProfileStorage
    private let deletion: any ProfileDeleting
    private let edits = PassthroughSubject<Edit, Never>()
    var changes: AnyPublisher<Edit, Never> { edits.eraseToAnyPublisher() }

    init(storage: any ProfileStorage, deletion: any ProfileDeleting) {
        self.storage = storage
        self.deletion = deletion
        list = storage.loadProfiles()
    }

    private func save(_ edit: Edit = .saved) {
        storage.saveProfiles(list)
        edits.send(edit)
    }

    /// More than one: only then does anything about profiles show.
    var several: Bool { list.count > 1 }

    func profile(_ id: UUID) -> Profile { list.first { $0.id == id } ?? .personal }

    // MARK: - making, renaming, deleting

    /// A new profile and its first space, which shares the profile's own
    /// store: signed out of everything, with nothing in its history.
    /// `home`: the space it starts with, for one made by an import.
    @discardableResult
    func add(named name: String, home: Space? = nil) -> Profile {
        let id = UUID()
        var space = home ?? Space(id: UUID(), name: name, colour: 0, icon: "house")
        space.profile = id
        space.sharesSignIns = true
        let made = Profile(id: id, name: name, home: space.id)
        list.append(made)
        save(.added(space))
        return made
    }

    /// A profile's own downloads folder, or nil to go back to Personal's.
    func setDownloads(_ id: UUID, to folder: URL?) {
        guard id != Profile.personalID, let at = list.firstIndex(where: { $0.id == id }) else { return }
        list[at].downloads = folder?.path
        save()
    }

    func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let at = list.firstIndex(where: { $0.id == id }) else { return }
        list[at].name = name
        save()
    }

    /// One place to the left (-1) or right (1), with its spaces: the order
    /// of the space's menu, ⌃1–⌃9 and the swipe with profiles in one window.
    func move(_ id: UUID, by step: Int) {
        guard let at = list.firstIndex(where: { $0.id == id }), list.indices.contains(at + step) else { return }
        list.swapAt(at, at + step)
        save()
    }

    /// Its home deleted: the space that takes its place.
    func rehome(_ id: UUID, to space: UUID) {
        guard let at = list.firstIndex(where: { $0.id == id }), list[at].home != space else { return }
        list[at].home = space
        save()
    }

    /// A profile and all it holds, gone: its windows close, its spaces go
    /// with their tabs and pins, and its cookies, sign-ins, site data,
    /// history and bookmarks are erased from this Mac. Personal stays.
    func delete(_ id: UUID) {
        guard id != Profile.personalID, list.contains(where: { $0.id == id }) else { return }
        deletion.remove(id)
        list.removeAll { $0.id == id }
        save()
    }
}
