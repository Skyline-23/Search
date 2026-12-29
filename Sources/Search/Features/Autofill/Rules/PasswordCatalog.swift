import Foundation

/// A snapshot of names only. Build the ordered site groups once, keeping
/// distinct form and HTTP accounts, even when the usernames are identical.
struct PasswordCatalog: Sendable {
    struct Site: Sendable, Equatable {
        let host: String
        let logins: [Kept]
    }

    let count: Int
    let sites: [Site]

    init(_ entries: [Kept]) {
        count = entries.count
        sites = Dictionary(grouping: entries, by: \.host).map { host, logins in
            Site(host: host, logins: logins.sorted { $0.user < $1.user })
        }.sorted { $0.host < $1.host }
    }

    func matching(_ query: String) -> [Site] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return sites }
        return sites.compactMap { site in
            if site.host.contains(needle) { return site }
            let matches = site.logins.filter {
                $0.user.lowercased().contains(needle) || $0.http?.origin.contains(needle) == true
                    || $0.http?.realm?.lowercased().contains(needle) == true
            }
            return matches.isEmpty ? nil : Site(host: site.host, logins: matches)
        }
    }
}
