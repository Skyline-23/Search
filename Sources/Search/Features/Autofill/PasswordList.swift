import Combine
import Foundation

/// The list only needs account metadata. It cannot request a secret.
protocol PasswordInventory: Sendable {
    func all() -> [Kept]
}

protocol PasswordCatalogReading: Sendable {
    func read() async -> PasswordCatalog
}

private struct CatalogReader: PasswordCatalogReading {
    let inventory: any PasswordInventory

    func read() async -> PasswordCatalog {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: PasswordCatalog(inventory.all()))
            }
        }
    }
}

/// A window's Passwords panels share one read. A request for another list
/// after a write supersedes any lookup that may still see the old contents.
@MainActor
final class PasswordList: ObservableObject {
    private let reader: any PasswordCatalogReading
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

    init(reader: any PasswordCatalogReading) { self.reader = reader }

    convenience init(library: any PasswordInventory) {
        self.init(reader: CatalogReader(inventory: library))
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
        task = Task { [weak self, reader] in
            guard !Task.isCancelled else { return }
            let result = await reader.read()
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            self.catalog = result
            self.sites = result.matching(self.hunting)
        }
    }

    func inventoryCount() async -> Int { await reader.read().count }

    func settle() async {
        while let task { await task.value }
    }
}
