import WebKit

/// The installed app's per-profile extension domains and website controllers.
@MainActor
final class InstalledExtensions: ExtensionStorage {
    let startsAutomatically = true
    let proxy: BrowserProxy
    var separateProfiles: Bool { proxy.separateProfiles }
    let activity: any IdleSource = SystemIdleSource()
    let requests: any ExtensionRequests
    private let settings: UserDefaults

    init(settings: UserDefaults, proxy: BrowserProxy) {
        self.settings = settings
        self.proxy = proxy
        requests = StoreRequests(sessions: proxy.sessions)
    }

    func directory(for profile: UUID) -> URL {
        if profile == Profile.personalID { return Store.folder.appendingPathComponent("Extensions", isDirectory: true) }
        return Store.folder.appendingPathComponent("ProfileExtensions", isDirectory: true)
            .appendingPathComponent(profile.uuidString, isDirectory: true)
    }

    private func suite(_ profile: UUID) -> String {
        "com.officecommun.search.extensions." + (Store.world ?? "main") + "." + profile.uuidString
    }

    func preferences(for profile: UUID) -> UserDefaults {
        if profile == Profile.personalID { return settings }
        guard let store = UserDefaults(suiteName: suite(profile)) else {
            preconditionFailure("Could not open the profile's extension settings")
        }
        return store
    }

    @available(macOS 15.4, *)
    func configuration(for profile: UUID) -> WKWebExtensionController.Configuration {
        if profile != Profile.personalID { return .init(identifier: profile) }
        if Store.testing && !Store.ownContainer { return .init(identifier: Store.probeStore(2)) }
        return .default()
    }

    @available(macOS 15.4, *)
    func changed(_ owner: Extensions) { proxy.extensionsChanged(owner) }

    @available(macOS 15.4, *)
    func erase(_ profile: UUID, controller: WKWebExtensionController?) {
        proxy.forget(profile: profile)
        let root = directory(for: profile)
        guard controller != nil || FileManager.default.fileExists(atPath: root.path) else { return }
        UserDefaults.standard.removePersistentDomain(forName: suite(profile))
        try? FileManager.default.removeItem(at: root)
        // The profile's website store is erased by Profiles.delete. WebKit
        // keeps extension local storage in a separate, identified store.
        Task {
            let controller = controller ?? WKWebExtensionController(configuration: .init(identifier: profile))
            let types = WKWebExtensionController.allExtensionDataTypes
            let records = await controller.dataRecords(ofTypes: types)
            if !records.isEmpty { await controller.removeData(ofTypes: types, from: records) }
        }
    }
}

private struct StoreRequests: ExtensionRequests {
    let sessions: ProxySessions

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await sessions.session.data(for: request)
    }
}
