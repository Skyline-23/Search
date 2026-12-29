import Combine
import Foundation

struct KeychainPasswords: PasswordLibrary {
    let protection: PasswordProtection

    func all() -> [Kept] { Vault.all() }
    func exact(_ host: String) -> [Kept] { Vault.kept(for: host) }

    func save(_ login: Login) -> Bool {
        Vault.save(host: login.host, user: login.user, password: login.password, used: login.used, clear: login.clear)
    }

    func touch(_ login: Login) { Vault.touch(login) }
    func forget(_ login: Kept) -> Bool { Vault.forget(login) }
    func secret(of login: Kept) -> String? { Vault.secret(of: login) }
    @MainActor func isNever(_ host: String) -> Bool { protection.isNever(host) }

    @MainActor func exclude(_ hosts: Set<String>) { protection.never.formUnion(hosts) }

    @MainActor func prove(_ reason: String) -> AnyPublisher<Bool, Never> {
        protection.prove(reason)
    }

    func take(csv: String, control: ImportFile.Control) -> (kept: Int, skipped: Int) {
        Vault.take(csv: csv, control: control)
    }

    func remembered(in space: HTTPAuthSpace) -> Kept? { Vault.kept(forHTTP: space).first }
    func credential(for space: HTTPAuthSpace) -> HTTPAuthCredential? { Vault.httpCredential(for: space) }

    func submit(_ credential: HTTPAuthCredential, for space: HTTPAuthSpace, remember: Bool, remembered: String?) -> Bool {
        HTTPAuthentication.submit(credential, for: space, remember: remember, remembered: remembered)
    }
}

extension KeychainPasswords: PasswordAccess {
    func accounts(_ host: String, _ wide: Bool) -> [Kept] { Vault.kept(matching: host, wide: wide) }
    func ask(_ host: String, _ shy: Bool) -> AnyPublisher<Bool, Never> {
        protection.ask(host, shy: shy)
    }
    func login(_ kept: Kept) -> Login? { Vault.login(kept) }
    func touch(_ kept: Kept) { Vault.touch(kept) }
}
