import Foundation

/// The feature stays dormant until a page, its settings or the signed
/// update feed first needs it. Opening a regular page needs no engine.
@MainActor
final class PageAssistance {
    let settings: UserDefaults
    private let folder: URL
    private(set) lazy var engine = AIEngine(folder: folder)

    private let temporaryKeys: Bool
    private(set) lazy var account = AIAccount(temporary: temporaryKeys)

    init(settings: UserDefaults, folder: URL, temporaryKeys: Bool) {
        self.temporaryKeys = temporaryKeys
        self.settings = settings
        self.folder = folder.appendingPathComponent("AI", isDirectory: true)
    }

    /// Replacing the endpoint also retires its sign-in flow and test keys.
    func useTestServer(_ url: URL) -> Bool {
        guard Store.testing, temporaryKeys, AIClient.isLoopback(url) else { return false }
        if account.client.testServer != url {
            account = AIAccount(temporary: true, testServer: url)
        }
        return true
    }
}

@MainActor
final class AIAccount {
    let keys: AIKeys
    let client: AIClient
    private(set) lazy var signIn = AISignIn(client: client, keys: keys)

    fileprivate init(temporary: Bool, testServer: URL? = nil) {
        keys = AIKeys(temporary: temporary)
        client = AIClient(testServer: testServer)
    }
}
