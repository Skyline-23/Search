import Combine
import Foundation

/// The same protection is shared by windows of one application. No
/// website, password, or approval is written into a process-wide store.
@MainActor
final class PasswordProtection {
    private let settings: UserDefaults
    private let owner: any DeviceOwner
    private let locks: AnyPublisher<Void, Never>
    private var watch: AnyCancellable?
    private let invalidated = PassthroughSubject<Void, Never>()
    var probe: ProbeOwner? { owner as? ProbeOwner }

    init(settings: UserDefaults, owner: any DeviceOwner, locks: AnyPublisher<Void, Never>) {
        self.settings = settings
        self.owner = owner
        self.locks = locks
    }

    private let neverKey = "passwords.never"
    var never: Set<String> {
        get { Set(settings.stringArray(forKey: neverKey) ?? []) }
        set { settings.set(Array(newValue).sorted(), forKey: neverKey) }
    }

    func isNever(_ host: String) -> Bool {
        let excluded = never
        return excluded.contains(host) || excluded.contains(Vault.registrable(host))
    }

    /// Showing a saved password always asks. A fill can reuse a recent
    /// answer, but must not authorize a later reveal.
    func prove(_ reason: String) -> AnyPublisher<Bool, Never> {
        Deferred { [self] in
            if watch == nil { watch = locks.sink { [weak self] in self?.forget() } }
            return owner.request(reason, until: invalidated.eraseToAnyPublisher()).map(\.allowsPassword)
        }.eraseToAnyPublisher()
    }

    /// Settings › Passwords › Ask for Touch ID before filling (idea 993):
    /// one of Search's own passwords goes into a page only once the Mac's
    /// owner has said so — Touch ID, the watch, or the Mac's password where
    /// there is no Touch ID — as Safari's "Use Touch ID to AutoFill" and
    /// Chrome's "Use your screen lock when filling passwords" ask. Off unless
    /// turned on. Apple Passwords' rows and extensions' fills are theirs to
    /// guard, not this.
    ///
    /// One yes holds for `grace`, Chrome's minute, so a sign-in that wants
    /// its password again a moment later, or a second tab of the same site,
    /// isn't asked twice: for that site alone (its registrable domain), and
    /// for private tabs or ordinary ones, whichever it was said in, never
    /// both. It ends early when the screens sleep or lock, or the session
    /// switches away. Every fill of a kept password goes through
    /// `Browser.choose(_: Kept)`, by click, by Return or by a test's pick,
    /// and that is where it asks: nothing is ever filled on page load.
    private let grace: TimeInterval = 60
    private var provenAt: [String: Date] = [:]
    private var request: UUID?
    var asking: Bool { request != nil }
    private(set) var asked = 0

    private func key(_ host: String, shy: Bool) -> String {
        (shy ? "private " : "") + Vault.registrable(host)
    }

    func fresh(_ host: String? = nil, shy: Bool = false, at now: Date = Date()) -> Bool {
        if let host {
            guard let date = provenAt[key(host, shy: shy)] else { return false }
            return (0..<grace).contains(now.timeIntervalSince(date))
        }
        return provenAt.values.contains { (0..<grace).contains(now.timeIntervalSince($0)) }
    }

    func ask(_ host: String, shy: Bool) -> AnyPublisher<Bool, Never> {
        Deferred { [self] in begin(host, shy: shy) }.eraseToAnyPublisher()
    }

    private func begin(_ host: String, shy: Bool) -> AnyPublisher<Bool, Never> {
        if fresh(host, shy: shy) { return Just(true).eraseToAnyPublisher() }
        guard !asking else { return Just(false).eraseToAnyPublisher() }
        let id = UUID()
        request = id
        if probe != nil { asked += 1 }
        return prove("fill your password for \(host)").handleEvents(receiveOutput: { [weak self] ok in
            guard let self, self.request == id else { return }
            self.request = nil
            if ok { self.provenAt[self.key(host, shy: shy)] = Date() }
        }, receiveCancel: { [weak self] in
            if self?.request == id { self?.request = nil }
        }).eraseToAnyPublisher()
    }

    func forget() {
        provenAt.removeAll()
        invalidated.send(())
    }

    func age(_ seconds: TimeInterval) {
        guard probe != nil else { return }
        for site in provenAt.keys { provenAt[site] = Date().addingTimeInterval(-seconds) }
    }
}
