import Combine
import Foundation

/// A window's Passwords panels share one read. A request for another list
/// after a write supersedes any lookup that may still see the old contents.
@MainActor
final class PasswordList: ObservableObject {
    typealias Read = @Sendable () async -> PasswordCatalog
    private let read: Read
    private var panels = Set<UUID>()
    private var task: Task<Void, Never>?
    private var catalog: PasswordCatalog?
    @Published private(set) var sites: [PasswordCatalog.Site] = []
    @Published var hunting = "" {
        didSet { if hunting != oldValue, let catalog { sites = catalog.matching(hunting) } }
    }
    @Published var forgetting = false
    var count: Int { catalog?.count ?? 0 }
    var loading: Bool { catalog == nil }

    init(read: @escaping Read) { self.read = read }

    convenience init(library: any PasswordLibrary) {
        self.init(load: { library.all() })
    }

    convenience init(load: @escaping @Sendable () -> [Kept]) {
        self.init(read: {
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(returning: PasswordCatalog(load()))
                }
            }
        })
    }

    func appear(_ id: UUID) {
        panels.insert(id)
        refresh()
    }

    func disappear(_ id: UUID) {
        panels.remove(id)
        if panels.isEmpty { close() }
    }

    func close() {
        panels.removeAll()
        task?.cancel()
        task = nil
        catalog = nil
        sites = []
    }

    /// Hidden windows do not need to enumerate the keychain on every save.
    /// Their next appearance will fetch a fresh list.
    func changed() {
        if !panels.isEmpty { refresh(replacing: true) }
    }

    private func refresh(replacing: Bool = false) {
        if task != nil, !replacing { return }
        task?.cancel()
        task = Task { [weak self, read] in
            guard !Task.isCancelled else { return }
            let result = await read()
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            self.catalog = result
            self.sites = result.matching(self.hunting)
        }
    }

    func inventoryCount() async -> Int { await read().count }

    func settle() async {
        while let task { await task.value }
    }
}
