import Dispatch
import Foundation
import Security

/// The presenter sees public certificate information. SecIdentity stays
/// on the serial executor that queried the keychain.
package struct ClientIdentity: Sendable {
    package let certificate: Data
    let name: String
    let issuer: String
    let expires: Date?

    package var label: String {
        var text = name
        if !issuer.isEmpty { text += " — issued by \(issuer)" }
        if let expires { text += ", expires \(expires.formatted(date: .abbreviated, time: .omitted))" }
        return text
    }
}

package enum ClientCertificateOffer: Sendable {
    case preferred(URLCredential)
    case choices([ClientIdentity])
}

package protocol ClientCertificateQuery: Actor {
    func find(in space: URLProtectionSpace) async -> ClientCertificateOffer
    func credential(for certificate: Data) async -> URLCredential?
}

package protocol ClientCertificateSource: Sendable {
    func query() -> any ClientCertificateQuery
}

package struct KeychainCertificates: ClientCertificateSource {
    package init() {}

    private let queue = DispatchSerialQueue(label: "Search.client-certificates", qos: .userInitiated)
    package func query() -> any ClientCertificateQuery { KeychainQuery(queue: queue) }
}

/// One challenge group owns its results. Security framework calls may
/// block, so run them on a dedicated queue outside the cooperative pool.
private actor KeychainQuery: ClientCertificateQuery {
    nonisolated let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var available: [Data: SecIdentity] = [:]

    init(queue: DispatchSerialQueue) {
        self.queue = queue
    }

    func find(in space: URLProtectionSpace) -> ClientCertificateOffer {
        let issuers = space.distinguishedNames
        if let preferred = Self.preferred(for: space, issuers: issuers) {
            return .preferred(Self.credential(preferred))
        }
        return .choices(matching(issuers))
    }

    func credential(for certificate: Data) -> URLCredential? {
        available[certificate].map(Self.credential)
    }

    /// Your identities whose certificate was issued by one of the
    /// authorities the site names, still valid today. A site that names none
    /// takes any of them, as in Safari.
    private func matching(_ issuers: [Data]?) -> [ClientIdentity] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassIdentity,
            kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnRef: true,
        ]
        if let issuers, !issuers.isEmpty { query[kSecMatchIssuers] = issuers }
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let identities = found as? [SecIdentity] else { return [] }
        return identities.compactMap { identity -> ClientIdentity? in
            var cert: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert else { return nil }
            let bytes = SecCertificateCopyData(cert) as Data
            guard available[bytes] == nil else { return nil }
            let (issuer, expires) = Self.describe(cert)
            if let expires, expires < Date() { return nil }
            let name = SecCertificateCopySubjectSummary(cert) as String? ?? "Certificate"
            available[bytes] = identity
            return ClientIdentity(certificate: bytes, name: name, issuer: issuer, expires: expires)
        }
    }

    /// The identity you set for this site yourself (Keychain Access ›
    /// New Identity Preference), which Safari uses without asking.
    private static func preferred(for space: URLProtectionSpace, issuers: [Data]?) -> SecIdentity? {
        let port = space.port == 443 || space.port == 0 ? "" : ":\(space.port)"
        let valid = (issuers?.isEmpty == false ? issuers : nil) as CFArray?
        for name in ["https://\(space.host)\(port)/", space.host] {
            if let identity = SecIdentityCopyPreferred(name as CFString, nil, valid) { return identity }
        }
        return nil
    }

    /// The answer the site gets: the identity, with the authorities between
    /// it and its root, for a server that doesn't keep them itself.
    private static func credential(_ identity: SecIdentity) -> URLCredential {
        var cert: SecCertificate?
        var between: [SecCertificate] = []
        if SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert {
            var trust: SecTrust?
            if SecTrustCreateWithCertificates(cert, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let trust {
                // Use only intermediates available on this Mac. Do not fetch a chain.
                SecTrustSetNetworkFetchAllowed(trust, false)
                _ = SecTrustEvaluateWithError(trust, nil)
                let chain = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
                // Not the certificate itself (it goes as the identity), and
                // not a root, which the server has or doesn't.
                between = chain.dropFirst().filter { !selfSigned($0) }
            }
        }
        // Never kept by the network layer: what is remembered is kept here,
        // per space and site (a private tab: per tab), where an agent's never looks.
        return URLCredential(identity: identity, certificates: between.isEmpty ? nil : between, persistence: .none)
    }

    private static func selfSigned(_ cert: SecCertificate) -> Bool {
        let subject = SecCertificateCopyNormalizedSubjectSequence(cert) as Data?
        let issuer = SecCertificateCopyNormalizedIssuerSequence(cert) as Data?
        return subject != nil && subject == issuer
    }

    /// The issuer's common name and the date the certificate stops being valid.
    private static func describe(_ cert: SecCertificate) -> (String, Date?) {
        let keys = [kSecOIDX509V1IssuerName, kSecOIDX509V1ValidityNotAfter] as CFArray
        guard let values = SecCertificateCopyValues(cert, keys, nil) as? [CFString: Any] else { return ("", nil) }
        var issuer = ""
        if let entry = values[kSecOIDX509V1IssuerName] as? [CFString: Any],
           let parts = entry[kSecPropertyKeyValue] as? [[CFString: Any]] {
            let named = parts.first { ($0[kSecPropertyKeyLabel] as? String) == (kSecOIDCommonName as String) }
                ?? parts.first { ($0[kSecPropertyKeyLabel] as? String) == (kSecOIDOrganizationName as String) }
            issuer = named?[kSecPropertyKeyValue] as? String ?? ""
        }
        var expires: Date?
        if let entry = values[kSecOIDX509V1ValidityNotAfter] as? [CFString: Any],
           let seconds = (entry[kSecPropertyKeyValue] as? NSNumber)?.doubleValue {
            expires = Date(timeIntervalSinceReferenceDate: seconds)
        }
        return (issuer, expires)
    }
}
