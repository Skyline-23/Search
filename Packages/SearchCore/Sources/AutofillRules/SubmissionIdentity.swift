import Foundation
import URLRules

/// One tab's preceding username step. A site can span origins, a write to
/// the system password provider must be attributed to the submitting origin.
public struct PreviousName: Sendable {
    private let site: String
    private let name: String
    fileprivate let origin: String?
    private let received: Date

    public init?(_ name: String, on page: URL?, at time: Date, siteOf: (String) -> String) {
        guard !name.isEmpty, name.count <= 256, let host = page?.host()?.lowercased() else { return nil }
        self.name = name
        self.site = siteOf(host)
        self.origin = WebOrigin.origin(of: page)
        self.received = time
    }

    public func value(on page: URL?, at time: Date, siteOf: (String) -> String) -> String? {
        guard time.timeIntervalSince(received) < 300,
              let host = page?.host()?.lowercased(), siteOf(host) == site else { return nil }
        return name
    }
}

/// Decides which name can accompany a submission. Neither the password nor
/// the provider connection needs to enter the rules package.
public struct SubmissionIdentity: Equatable, Sendable {
    public let host: String
    public let name: String
    public let cleartext: Bool
    public let appleOrigin: String?
    public let asksName: Bool

    public init?(page: URL?, user: String, previous: PreviousName?, updateOnly: Bool,
                 newPassword: Bool, at time: Date, siteOf: (String) -> String) {
        guard let host = page?.host()?.lowercased() else { return nil }
        self.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        cleartext = page?.scheme?.lowercased() == "http"
        // An account change belongs to this form. For signup, Search
        // keeps the previous step's name while Apple asks again (#2634).
        asksName = newPassword && user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if user.isEmpty && !updateOnly {
            name = previous?.value(on: page, at: time, siteOf: siteOf) ?? ""
        } else {
            name = user
        }
        let origin = AccountPolicy.saveOrigin(for: page)
        let mayOffer = updateOnly || asksName || !user.isEmpty || (!name.isEmpty && previous?.origin == origin)
        appleOrigin = mayOffer ? origin : nil
    }
}
