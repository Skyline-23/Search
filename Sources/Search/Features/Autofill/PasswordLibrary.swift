import Foundation

/// The local library also backs the management screen and file imports.
/// Reading account metadata, authorizing and reading a secret are separate
/// operations. Background import and bulk removal never hold a window.
protocol PasswordLibrary: Sendable {
    func all() -> [Kept]
    func exact(_ host: String) -> [Kept]
    func save(_ login: Login) -> Bool
    func touch(_ login: Login)
    func forget(_ login: Kept) -> Bool
    func secret(of login: Kept) -> String?
    func isNever(_ host: String) -> Bool
    @MainActor func exclude(_ hosts: Set<String>)
    @MainActor func prove(_ reason: String, _ answer: @escaping (Bool) -> Void)
    func take(csv: String, control: ImportFile.Control) -> (kept: Int, skipped: Int)
    func remembered(in space: HTTPAuthSpace) -> Kept?
    func credential(for space: HTTPAuthSpace) -> HTTPAuthCredential?
    func submit(_ credential: HTTPAuthCredential, for space: HTTPAuthSpace, remember: Bool, remembered: String?) -> Bool
}
