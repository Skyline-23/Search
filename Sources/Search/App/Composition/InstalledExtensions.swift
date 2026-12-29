import WebKit

/// The installed app's per-profile extension domains and website controllers.
@MainActor
final class InstalledExtensions: ExtensionStorage {
    let startsAutomatically = true
    let proxy: BrowserProxy
    var separateProfiles: Bool { proxy.separateProfiles }
    let activity: any IdleSource = SystemIdleSource()
    let requests: any ExtensionRequests
    private let folder: URL
    private let settings: UserDefaults

    init(folder: URL, settings: UserDefaults, proxy: BrowserProxy) {
        self.folder = folder
        self.settings = settings
        self.proxy = proxy
        requests = StoreRequests(sessions: proxy.sessions)
    }

    /// The browser and its extensions share the Mac's clipboard. The
    /// hidden copy probe can supply a named pasteboard of its own.
    private(set) lazy var clipboard: NSPasteboard = {
        guard Store.testing, let name = ProcessInfo.processInfo.environment["SEARCH_CLIPBOARD"],
              !name.isEmpty else { return .general }
        return NSPasteboard(name: NSPasteboard.Name(name))
    }()

    var safariApplications: [URL] {
        Store.testing ? [folder.appendingPathComponent("Applications")] : SafariApps.places
    }

    /// Where Chromium browsers look, per user and for the whole Mac.
    var nativeHostFolders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support")
        // A probe's world reads its own folder first, so a test can run a
        // host of its own without leaving a file in a browser's folder.
        let probe = Store.testing ? [folder.appendingPathComponent("NativeMessagingHosts")] : []
        return probe + [
            support.appendingPathComponent("Google/Chrome/NativeMessagingHosts"),
            support.appendingPathComponent("Chromium/NativeMessagingHosts"),
            support.appendingPathComponent("Microsoft Edge/NativeMessagingHosts"),
            support.appendingPathComponent("BraveSoftware/Brave-Browser/NativeMessagingHosts"),
            support.appendingPathComponent("Arc/User Data/NativeMessagingHosts"),
            URL(fileURLWithPath: "/Library/Google/Chrome/NativeMessagingHosts"),
            URL(fileURLWithPath: "/Library/Application Support/Chromium/NativeMessagingHosts"),
            URL(fileURLWithPath: "/Library/Microsoft/Edge/NativeMessagingHosts"),
            // Read last: a host of the same name that Chrome or the system knows comes first.
            support.appendingPathComponent("Vivaldi/NativeMessagingHosts"),
            support.appendingPathComponent("com.operasoftware.Opera/NativeMessagingHosts"),
        ]
    }

    func directory(for profile: UUID) -> URL {
        if profile == Profile.personalID { return folder.appendingPathComponent("Extensions", isDirectory: true) }
        return folder.appendingPathComponent("ProfileExtensions", isDirectory: true)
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
        settings.removePersistentDomain(forName: suite(profile))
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
