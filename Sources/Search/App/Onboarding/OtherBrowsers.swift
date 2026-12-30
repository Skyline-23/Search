import SwiftUI
import WebKit

@MainActor
struct BrowserMenuSource {
    let apps: any BrowserDestinations
    let probe: LinkProbe?

    func open(_ url: URL, in app: OtherBrowsers.App) {
        if let probe {
            probe.handedOff.append("browser: " + app.id)
            return
        }
        apps.open(url, with: app.path)
    }
}

/// The same destinations in a tab's and a bookmark's SwiftUI menu and in
/// WebKit's link menu. Ask macOS about a plain web address, so an app that
/// handles a particular site's links doesn't appear as a browser.
@MainActor
struct OtherBrowsers {
    struct App: Identifiable {
        let id: String
        let name: String
        let path: URL
    }

    let url: URL
    let apps: [App]
    private let source: BrowserMenuSource

    init?(_ url: URL?, from tab: Tab?, enabled: Bool) {
        guard enabled, let tab, !tab.shy, tab.store.isPersistent,
              let url, ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        var seen = Set<String>()
        let source = tab.services.destinations
        let choices = source.apps.installedBrowsers().filter {
            $0.id != Bundle.main.bundleIdentifier && !$0.id.hasPrefix("com.officecommun.search")
                && seen.insert($0.id).inserted
        }
        guard !choices.isEmpty else { return nil }
        self.url = url
        self.source = source
        apps = choices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var menu: some View {
        Menu("Open in Another Browser") {
            ForEach(apps) { app in
                Button(app.name) { source.open(url, in: app) }
            }
        }
    }

    var linkItem: NSMenuItem {
        let item = NSMenuItem(title: "Open Link in Another Browser", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for app in apps {
            menu.addItem(Pick(app: app, url: url, source: source))
        }
        item.submenu = menu
        return item
    }

    @MainActor private final class Pick: NSMenuItem {
        private let app: App
        private let url: URL
        private let source: BrowserMenuSource

        init(app: App, url: URL, source: BrowserMenuSource) {
            self.app = app
            self.url = url
            self.source = source
            super.init(title: app.name, action: #selector(pick), keyEquivalent: "")
            target = self
        }

        required init(coder: NSCoder) { fatalError() }

        @objc private func pick() { source.open(url, in: app) }
    }
}
