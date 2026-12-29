extension Browsers {
    /// A site's icon can reach a tab in any window of this application,
    /// including the rows parked in other spaces. Each tab still chooses its
    /// page and private variant, or keeps the live icon only its page drew.
    func refreshIcons(for site: String) {
        let lower = site.lowercased()
        let withWWW = "www." + lower
        let withoutWWW = lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : nil
        let dark = Favicons.dark
        func refresh(_ tabs: [Tab]) {
            for tab in tabs {
                guard let key = tab.iconSite, key == lower || key == withWWW || key == withoutWWW else { continue }
                tab.adoptIcon(dark: dark)
            }
        }
        for browser in all {
            refresh(browser.tabs)
            for row in browser.parked.values { refresh(row.tabs) }
        }
    }
}
