import Foundation

/// Opened once by the application delegate. A probe can never fall back
/// to the user's defaults when the requested suite is unavailable.
struct LaunchStorage {
    let settings: UserDefaults
    let folder: URL

    init() {
        folder = Store.folder
        if Store.testing {
            let name = Self.suite(for: Store.world ?? "test")
            guard let probe = UserDefaults(suiteName: name) else {
                preconditionFailure("Could not open the isolated Search preferences")
            }
            settings = probe
        } else {
            settings = .standard
            Self.carryOver(from: UserDefaults(suiteName: "com.driceroland.officebrowser"), into: settings)
            Self.migrateFolder(to: folder)
        }
    }

    static func suite(for world: String) -> String {
        world == "test" ? "com.officecommun.search.test" : "com.officecommun.search.test.\(world)"
    }

    /// The app was called Office Browser until September 2026. Everything it
    /// kept — the session, the pins, the history, what is hidden on each site
    /// — moves to the new name the first time the new name runs, and the
    /// settings are copied across. Nothing is left to be lost.
    static func migrateFolder(to home: URL) {
        let old = home.deletingLastPathComponent().appendingPathComponent("Office Browser", isDirectory: true)
        let files = FileManager.default
        if !files.fileExists(atPath: home.path), files.fileExists(atPath: old.path) {
            try? files.moveItem(at: old, to: home)
        }
    }

    /// The old bundle's defaults, read once and written under the new one.
    static func carryOver(from old: @autoclosure () -> UserDefaults?, into fresh: UserDefaults) {
        guard !fresh.bool(forKey: "carried"), let old = old() else { return }
        for (key, value) in old.dictionaryRepresentation()
        where fresh.object(forKey: key) == nil && !key.hasPrefix("NS") && !key.hasPrefix("Apple") {
            fresh.set(value, forKey: key)
        }
        // The window comes back where it was, under its new name.
        if let frame = old.string(forKey: "NSWindow Frame office-browser") {
            fresh.set(frame, forKey: "NSWindow Frame search")
        }
        fresh.set(true, forKey: "carried")
    }
}
