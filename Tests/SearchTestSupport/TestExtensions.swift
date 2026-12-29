import Combine
import WebKit
@testable import Search

/// Each application owns its extension controllers, including Personal.
/// No installed scripts, startup workers, proxy or automatic updates.
@MainActor
final class TestExtensions: ExtensionStorage {
    private final class Credentials: ProxyPasswordStore {
        private var stored = ""
        func read() -> String { stored }
        func write(_ password: String) { stored = password }
        func forget() { stored = "" }
    }

    private let sessions: ProxySessions
    private(set) lazy var proxy = BrowserProxy(defaults: settings, passwords: Credentials(), sessions: sessions,
                                               separateProfiles: separateProfiles)
    let startsAutomatically = false
    var separateProfiles: Bool { settings.bool(forKey: "profiles.extensions") }
    let requests: any ExtensionRequests
    let activity: any IdleSource = QuietDesktop()
    var safariApplications: [URL] { [folder.appendingPathComponent("Applications")] }
    var nativeHostFolders: [URL] { [folder.appendingPathComponent("NativeMessagingHosts")] }
    private let folder: URL
    private let settings: UserDefaults
    private var domains = [UUID: String]()
    private var board: NSPasteboard?

    var clipboard: NSPasteboard {
        if let board { return board }
        let made = NSPasteboard.withUniqueName()
        board = made
        return made
    }

    init(folder: URL, settings: UserDefaults, requests: any ExtensionRequests, sessions: ProxySessions) {
        self.sessions = sessions
        self.requests = requests
        self.folder = folder
        self.settings = settings
    }

    func directory(for profile: UUID) -> URL {
        folder.appendingPathComponent("Extensions", isDirectory: true)
            .appendingPathComponent(profile.uuidString, isDirectory: true)
    }

    func preferences(for profile: UUID) -> UserDefaults {
        if profile == Profile.personalID { return settings }
        let domain = domains[profile] ?? "extensions-" + UUID().uuidString
        domains[profile] = domain
        return UserDefaults(suiteName: domain)!
    }

    @available(macOS 15.4, *)
    func configuration(for profile: UUID) -> WKWebExtensionController.Configuration { .nonPersistent() }

    @available(macOS 15.4, *)
    func changed(_ owner: Extensions) {}

    @available(macOS 15.4, *)
    func erase(_ profile: UUID, controller: WKWebExtensionController?) {
        if let domain = domains.removeValue(forKey: profile) {
            settings.removePersistentDomain(forName: domain)
        }
        try? FileManager.default.removeItem(at: directory(for: profile))
    }

    func clear() {
        board?.releaseGlobally()
        board = nil
        for domain in domains.values { settings.removePersistentDomain(forName: domain) }
        domains.removeAll()
    }
}

extension WindowTestCase {
    @available(macOS 15.4, *)
    @MainActor var testExtensions: Extensions {
        testWindows.pageServices.extensions.owner(for: Profile.personalID)
    }
}

@MainActor
private struct QuietDesktop: IdleSource {
    var reading: IdleWatch.Reading { .init(locked: false, quiet: 0) }
    var signals: AnyPublisher<Void, Never> { Empty(completeImmediately: false).eraseToAnyPublisher() }
    func tick(after delay: TimeInterval) -> AnyPublisher<Void, Never> { signals }
}

struct OfflineExtensions: ExtensionRequests {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        throw URLError(.notConnectedToInternet)
    }
}
