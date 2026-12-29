import Foundation
import Security

@MainActor
protocol ProxyPasswordStore {
    func read() -> String
    func write(_ password: String) throws
    func forget()
}

/// The proxy password, in the data-protection keychain under Search's own
/// item, as `AIKeys.query` does: never in the settings file, a published
/// value, a log line or an error. A test run keeps it in memory and leaves
/// the real keychain alone.
final class ProxySecret: ProxyPasswordStore {
    private let service = "com.officecommun.search.proxy"
    private let account = "global"
    /// A test run's, gone when it quits, as AIKeys keeps its own.
    private var rehearsal: String?

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecUseDataProtectionKeychain as String: true,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Read only when a proxy with a username is set, so a browser with no
    /// proxy never touches the keychain at launch.
    func read() -> String {
        if Store.testing { return rehearsal ?? "" }
        var asked = query
        asked[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(asked as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let text = String(data: data, encoding: .utf8)
        else { return "" }
        return text
    }

    func write(_ password: String) throws {
        guard !password.isEmpty else { forget(); return }
        if Store.testing { rehearsal = password; return }
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrSynchronizable as String] = false
        item[kSecAttrLabel as String] = "Search — proxy password"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: status == errSecMissingEntitlement
                    ? "This copy of Search can't keep a password in the keychain."
                    : "The proxy password couldn't be kept in the keychain (\(status)).",
            ])
        }
    }

    /// Gone when the proxy is turned off, so nothing is left behind for a
    /// setting that is no longer there.
    func forget() {
        rehearsal = nil
        guard !Store.testing else { return }
        SecItemDelete(query as CFDictionary)
    }
}
