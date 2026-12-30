import Foundation
import URLRules

/// CFNetwork provides the same suffix list to pages, extensions and credentials.
/// Clients can pass a different function to the portable policy in tests.
enum PublicSuffix {
    /// Private to CFNetwork: without it, a page's own host is the only
    /// relying party it gets.
    private static let lookup: (@convention(c) (CFString) -> Bool)? = {
        guard let symbol = dlsym(dlopen("/System/Library/Frameworks/CFNetwork.framework/CFNetwork", RTLD_NOW), "_CFHostIsDomainTopLevel")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (CFString) -> Bool).self)
    }()

    static let test: (@Sendable (String) -> Bool)? = lookup.map { check in { @Sendable in check($0 as CFString) } }

    static func domain(_ host: String) -> String {
        Registrable.domain(of: host, isSuffix: test)
    }
}
