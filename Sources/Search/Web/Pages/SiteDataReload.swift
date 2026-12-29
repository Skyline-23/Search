import AppKit
import Combine
import WebKit

/// A reset for the site in front, in the store that page uses.
@MainActor
final class SiteDataReload {
    nonisolated static let command = "view.clearSiteAndReload"
    nonisolated static let title = "Clear Site Data and Reload…"
    private enum StoreKey: Hashable {
        case persistent(UUID?)
        case ephemeral(ObjectIdentifier)
    }
    private let sessions: SessionCookies
    private var clearing: Set<StoreKey> = []

    init(sessions: SessionCookies) { self.sessions = sessions }

    static func site(at address: URL?) -> String? {
        guard let address, let scheme = address.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = address.host(percentEncoded: false), !host.isEmpty else { return nil }
        return domain(host)
    }

    /// WebKit groups its website data records by registrable domain.
    static func includes(_ host: String, in site: String) -> Bool {
        domain(host) == site
    }

    private static func domain(_ host: String) -> String {
        let ascii = Hosts.ascii(host)
        return Hosts.isAddress(ascii) ? ascii.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                                     : Vault.registrable(ascii)
    }

    func clear(_ site: String, in store: WKWebsiteDataStore) async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await sessions.clearingSite(site, in: store) {
            let records = await store.dataRecords(ofTypes: types).filter { Self.includes($0.displayName, in: site) }
            if !records.isEmpty { await store.removeData(ofTypes: types, for: records) }
        }
    }

    /// Recheck both before and after clearing. A delayed answer must not
    /// reset a page that replaced the one that asked.
    func run(site: String, in store: WKWebsiteDataStore, over web: WKWebView,
             stillThere: @MainActor () -> Bool,
             present: @MainActor (NSAlert, WKWebView) -> Future<NSApplication.ModalResponse, Never> = {
                 Dialogs.response($0, over: $1)
             }) async -> Bool {
        let key: StoreKey = store.isPersistent ? .persistent(store.identifier) : .ephemeral(ObjectIdentifier(store))
        guard !Task.isCancelled, stillThere(), web.window?.attachedSheet == nil,
              clearing.insert(key).inserted else { return false }
        defer { clearing.remove(key) }
        let alert = NSAlert()
        alert.messageText = "Clear data for \(site) and reload?"
        alert.informativeText = "This clears cookies, storage and cached files. You may lose unsaved work or have to sign in again, even in other tabs."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Clear and Reload").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.buttons.first?.keyEquivalent = ""
        let answer = await present(alert, web).value
        guard answer == .alertFirstButtonReturn, !Task.isCancelled, stillThere() else { return false }
        await clear(site, in: store)
        return !Task.isCancelled && stillThere()
    }
}
