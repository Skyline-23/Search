import Foundation
import URLRules

/// The provider owns any passwords and authorizations. Rules need only
/// the offered account name and the sites attached to it.
public protocol SiteAccount: Equatable {
    var user: String { get }
    var sites: [String] { get }
}

public enum AccountPolicy {
    public static func host(of text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespaces)
        if !value.contains("://") { value = "https://" + value }
        // A website's, and nothing else: an Android app's login in an export
        // (android://…@com.vendor.app/) names a package, which can read as a
        // domain somebody else owns — com.vendor.app, .shopping… — and would
        // be offered to them.
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host()?.lowercased()
        else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Two strings may be canonically equivalent but have different
    /// scalars. Preserve the exact spelling sent to the site.
    public static func same(_ one: String, _ other: String) -> Bool {
        one.unicodeScalars.elementsEqual(other.unicodeScalars)
    }

    public static func belongs(_ server: String, to host: String, wide: Bool = true, domain: String? = nil,
                               registrable: (String) -> String) -> Bool {
        server == host || (wide && registrable(server) == (domain ?? registrable(host)))
    }

    public static func offers(on url: URL?, privateTab: Bool) -> String? {
        guard !privateTab, let url, url.scheme?.lowercased() == "https",
              let host = url.host()?.lowercased(), !host.isEmpty
        else { return nil }
        return host
    }

    /// A suggestion can span related sites. An update must identify
    /// exactly one name on the origin that submitted the form.
    public static func updateAccounts<Account: SiteAccount>(_ names: [Account], origin: String) -> [String] {
        let counts = Dictionary(grouping: names, by: \.user)
        return names.compactMap { account in
            guard !account.user.isEmpty, counts[account.user]?.count == 1,
                  matchesOrigin(account, origin: origin) else { return nil }
            return account.user
        }
    }

    public static func canUpdate<Account: SiteAccount>(_ names: [Account], user: String, origin: String) -> Bool {
        updateAccounts(names, origin: origin).contains { $0.utf8.elementsEqual(user.utf8) }
    }

    private static func matchesOrigin<Account: SiteAccount>(_ account: Account, origin: String) -> Bool {
        account.sites.contains { site in
            let address = site.contains("://") ? site : "https://" + site
            return saveOrigin(for: URL(string: address)) == origin
        }
    }

    public static func saveOrigin(for url: URL?) -> String? {
        guard let url, offers(on: url, privateTab: false) != nil,
              url.port.map({ (1...65535).contains($0) }) ?? true
        else { return nil }
        return WebOrigin.origin(of: url)
    }

    public static func belongs(_ sites: [String], to host: String, wide: Bool = true,
                                    registrable: (String) -> String) -> Bool {
        let domain = registrable(bare(host))
        return sites.contains { site in
            let parsed = Self.host(of: site)
            let site = bare(parsed.isEmpty ? site : parsed)
            return site == bare(host) || (wide && registrable(site) == domain)
        }
    }

    /// Codes kept at a parent may fill on a child. A sibling host
    /// and a public suffix never grant access to one another.
    public static func codeBelongs(_ domain: String, to host: String, wide: Bool = true,
                                        isSuffix: ((String) -> Bool)?)
        -> Bool {
        let parsed = Self.host(of: domain)
        let site = bare(parsed.isEmpty ? domain : parsed)
        let page = bare(host)
        if !site.isEmpty, site == page { return true }
        let address = page.contains(":") || page.allSatisfy { $0.isNumber || $0 == "." }
        guard wide, !address, site.contains("."), page.hasSuffix("." + site), let isSuffix else { return false }
        return !isSuffix(site)
    }

    public static func exactFirst<Account: SiteAccount>(_ logins: [Account], to host: String, wide: Bool = true,
                                       registrable: (String) -> String) -> [Account] {
        let site = logins.filter { belongs($0.sites, to: host, wide: wide, registrable: registrable) }
        let own = site.filter { belongs($0.sites, to: host, wide: false, registrable: registrable) }
        return own + site.filter { !own.contains($0) }
    }

    private static func bare(_ host: String) -> String {
        let host = host.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
