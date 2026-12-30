import Combine
import ExtensionEvents
import TransientPreferences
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
    private var preferencesByProfile = [UUID: UserDefaults]()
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
        if let stored = preferencesByProfile[profile] { return stored }
        let store = MemoryDefaults()
        preferencesByProfile[profile] = store
        return store
    }

    @available(macOS 15.4, *)
    func configuration(for profile: UUID) -> WKWebExtensionController.Configuration { .nonPersistent() }

    @available(macOS 15.4, *)
    func changed(_ owner: Extensions) {}

    @available(macOS 15.4, *)
    func erase(_ profile: UUID, controller: WKWebExtensionController?) {
        if let removed = preferencesByProfile.removeValue(forKey: profile) {
            for key in removed.dictionaryRepresentation().keys { removed.removeObject(forKey: key) }
        }
        try? FileManager.default.removeItem(at: directory(for: profile))
    }

    func clear() {
        preferencesByProfile.removeAll()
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

@MainActor
final class TestExtensionDevices: ExtensionDevices {
    private let source: any ClipboardSource
    var clipboard: NSPasteboard { source.board }

    init(clipboard: any ClipboardSource) { source = clipboard }

    var fontFamilies: [String] = []
    private(set) var notices: [String: ExtensionNotice] = [:]
    func deliver(_ notice: ExtensionNotice) async { notices[notice.id] = notice }
    func clearNotification(id: String) { notices[id] = nil }

    let speech: any ExtensionSpeech = TestVoice()
    func keepAwake(display: Bool) -> AnyCancellable? { nil }
    func reportActivity() {}

    private final class TestVoice: ExtensionSpeech {
        private(set) var isSpeaking = false
        var voices: [[String: Any]] { [] }
        func speak(_ text: String, enqueue: Bool, voice: String?, rate: Double?) { isSpeaking = true }
        func stop() { isSpeaking = false }
        func pause() { isSpeaking = false }
        func resume() { isSpeaking = true }
    }
}
