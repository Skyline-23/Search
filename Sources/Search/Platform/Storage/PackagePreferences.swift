import Foundation
import TransientPreferences

/// Each developer tools package reads just its own preferences suite.
@MainActor
protocol PackagePreferences {
    func open(_ name: String) -> UserDefaults
    func remove(_ name: String)
}

@MainActor
final class MacPackagePreferences: PackagePreferences {
    private var opened: [String: UserDefaults] = [:]

    func open(_ name: String) -> UserDefaults {
        if let existing = opened[name] { return existing }
        let store = UserDefaults(suiteName: name) ?? MemoryDefaults()
        opened[name] = store
        return store
    }

    func remove(_ name: String) {
        // Clear any handle already handed to a running package, and the
        // persisted domain even if the package was never loaded this launch.
        if let store = opened.removeValue(forKey: name) {
            if let fallback = store as? MemoryDefaults {
                for key in fallback.dictionaryRepresentation().keys { fallback.removeObject(forKey: key) }
            } else {
                store.removePersistentDomain(forName: name)
            }
        }
        UserDefaults().removePersistentDomain(forName: name)
    }
}
