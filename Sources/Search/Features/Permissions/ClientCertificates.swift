import AppKit
import Combine
import EventDelivery
import SitePermissions
import WebKit

// A site that asks who you are with a certificate rather than a password: a
// company's sign-in, a bank's, a government's. The certificate and its key
// are in your keychain; the site names the authorities it accepts, and you
// pick one of your identities issued by them, as Safari has you do.
//
// Nothing of yours is sent unless you chose it here, or set it yourself for
// that site in Keychain Access (an identity preference). A coding agent's
// tab never gets one. A private tab asks for itself, whatever was chosen
// elsewhere, and forgets its choice when it closes.

/// A certificate question held for one tab and one site. Every challenge
/// from that site while it is open waits on the same answer — a page opens
/// several connections at once, and each asks — and each is answered exactly
/// once, whatever happens: chosen, cancelled, or let go with its tab.
@MainActor
final class CertificateAsk {
    let tab: Tab.ID
    let site: String
    let key: String
    let shy: Bool
    let issuers: [Data]?
    let document: UInt64
    let load: UInt64
    let query: any ClientCertificateQuery
    weak var view: WKWebView?
    var work: Task<Void, Never>?
    var presenting = false
    private var replies: [AuthenticationReply]
    /// The sheet, once it is up, so a tab going away can take it down.
    weak var alert: NSAlert?

    init(tab: Tab, view: WKWebView, space: URLProtectionSpace, query: any ClientCertificateQuery,
         reply: AuthenticationReply) {
        self.tab = tab.id
        self.view = view
        self.query = query
        site = ClientCertificates.site(space)
        key = ClientCertificates.remembered(site, in: view)
        shy = tab.shy
        document = tab.documentGeneration
        load = tab.loadGeneration
        issuers = space.distinguishedNames
        replies = [reply]
    }

    func belongs(to page: Tab) -> Bool {
        open && !page.agent && page.id == tab && page.built === view && view != nil
            && page.documentGeneration == document && page.loadGeneration == load
    }

    var open: Bool { !replies.isEmpty }

    func join(_ reply: AuthenticationReply) {
        replies.append(reply)
    }

    func answer(_ disposition: URLSession.AuthChallengeDisposition, _ credential: URLCredential? = nil) {
        work?.cancel()
        work = nil
        let waiting = replies
        replies = []
        waiting.forEach { $0.answer(disposition, credential) }
    }

    /// Let go without a choice: nothing is sent.
    func drop() {
        // Answered first, so the sheet's own ending finds nothing to answer.
        answer(.useCredential, nil)
        if let alert, let sheet = alert.window.sheetParent {
            sheet.endSheet(alert.window, returnCode: .cancel)
        }
    }

    deinit { work?.cancel() }
}

/// Owned by the application, shared by its windows. Keep only the public
/// leaf for a choice. A new request must still find it among today's matches.
@MainActor
final class ClientCertificates {
    let source: any ClientCertificateSource

    init(source: any ClientCertificateSource) {
        self.source = source
    }

    /// The identity chosen for each site, this launch only, never for a
    /// private tab's. Keyed by the space's sign-ins (its website data store)
    /// as well as host and port: a space signed in apart from the others
    /// isn't answered for with what was chosen in another.
    var chosen: [String: Data] = [:]
    /// A private tab's choices: its own, for its own pages and what they
    /// load, never another tab's, and gone when it closes.
    var chosenInPrivate: [UUID: [String: Data]] = [:]

    /// A test run's picker: the identity at this index is chosen, or, nil,
    /// the picker is cancelled. Never a sheet on screen.
    var answerInTest: Int?
    /// What a test run's picker would have listed, each time it was asked.
    var askedInTest: [[String]] = []

    static func site(_ space: URLProtectionSpace) -> String {
        "\(space.host.lowercased()):\(space.port)"
    }

    static func remembered(_ site: String, in webView: WKWebView) -> String {
        let store = webView.configuration.websiteDataStore.identifier?.uuidString ?? "default"
        return "\(store) \(site)"
    }
}


extension Browser {
    /// The tab a page belongs to, wherever it is shown: the row, put away, a
    /// peek, a little window.
    func certificateTab(for webView: WKWebView) -> Tab? {
        anyTab(for: webView) ?? peekPage(of: webView)
            ?? windows.littleWindows.all.first { $0.tab.built === webView }?.tab
    }

    func clientCertificate(_ webView: WKWebView, _ space: URLProtectionSpace, _ reply: AuthenticationReply) {
        guard let tab = certificateTab(for: webView) else { return reply.answer(.useCredential) }
        if tab.agent {
            AgentControl.log.notice("a client certificate asked for in an agent's tab was refused")
            return reply.answer(.useCredential)
        }
        let site = ClientCertificates.site(space)
        if let same = prompts.certificateAsks.first(where: {
            $0.belongs(to: tab) && $0.site == site && $0.issuers == space.distinguishedNames
        }) {
            return same.join(reply)
        }
        let query = webPermissions.certificates.source.query()
        let request = CertificateAsk(tab: tab, view: webView, space: space, query: query, reply: reply)
        prompts.certificateAsks.append(request)
        request.work = Task { [weak self, weak request] in
            let offer = await query.find(in: space)
            guard let self, let request, owns(request) else { return }
            switch offer {
            case .preferred(let credential):
                // A per-site preference the user set in Keychain Access.
                finish(request, .useCredential, credential)
            case .choices(let matches):
                chooseCertificate(for: request, host: space.host, from: matches)
            }
        }
    }

    /// A tab can navigate, be transferred or be handed to an agent while
    /// the keychain is working, or while the picker is waiting in the queue.
    private func owns(_ request: CertificateAsk) -> Bool {
        guard request.open else { return false }
        guard let view = request.view, let tab = certificateTab(for: view), request.belongs(to: tab) else {
            prompts.certificateAsks.removeAll { $0 === request }
            request.drop()
            return false
        }
        return true
    }

    private func finish(_ request: CertificateAsk, _ disposition: URLSession.AuthChallengeDisposition,
                        _ credential: URLCredential? = nil) {
        prompts.certificateAsks.removeAll { $0 === request }
        request.answer(disposition, credential)
    }

    private enum IdentitySelection {
        case chose(ClientIdentity), declined, dismissed
    }

    private func chooseCertificate(for request: CertificateAsk, host: String, from matches: [ClientIdentity]) {
        guard !matches.isEmpty else { return finish(request, .performDefaultHandling) }
        let store = webPermissions.certificates
        let earlier = request.shy ? store.chosenInPrivate[request.tab]?[request.site] : store.chosen[request.key]
        if let earlier, matches.contains(where: { $0.certificate == earlier }) {
            return resolveCertificate(earlier, for: request, remember: false)
        }
        // One picker per tab. Only an explicit cancellation prevents later
        // requests on this document from opening another.
        guard !prompts.certificateDeclined.contains(request.tab),
              !prompts.certificateAsks.contains(where: { $0.tab == request.tab && $0.presenting }),
              let view = request.view else { return finish(request, .useCredential) }
        request.presenting = true
        let choice = PageReply<IdentitySelection>(dismissed: .dismissed) { choices in
            choices.sink { [weak self, weak request] value in
                guard let self, let request, owns(request) else { return }
                switch value {
                case .chose(let item):
                    resolveCertificate(item.certificate, for: request, remember: true)
                case .declined:
                    prompts.certificateDeclined.insert(request.tab)
                    finish(request, .useCredential)
                case .dismissed:
                    finish(request, .useCredential)
                }
            }
        }
        ask(from: view) { actions in
            actions.sink { [weak self, weak request, weak view] action in
                guard action == .present, let self, let request, let view, owns(request) else {
                    return choice.answer(.dismissed)
                }
                showCertificatePicker(request, host: host, found: matches, over: view, choice: choice)
            }
        }
    }

    private func resolveCertificate(_ certificate: Data, for request: CertificateAsk, remember: Bool) {
        let query = request.query
        request.work = Task { [weak self, weak request] in
            let credential = await query.credential(for: certificate)
            guard let self, let request, owns(request) else { return }
            if remember, credential != nil {
                let store = webPermissions.certificates
                if request.shy { store.chosenInPrivate[request.tab, default: [:]][request.site] = certificate }
                else { store.chosen[request.key] = certificate }
            }
            finish(request, .useCredential, credential)
        }
    }

    private func showCertificatePicker(_ ask: CertificateAsk, host: String, found: [ClientIdentity],
                                       over webView: WKWebView, choice: PageReply<IdentitySelection>) {
        if Store.testing {
            let store = webPermissions.certificates
            store.askedInTest.append(found.map(\.label))
            guard let index = store.answerInTest, found.indices.contains(index) else { return choice.answer(.declined) }
            return choice.answer(.chose(found[index]))
        }
        if Dialogs.window(for: webView)?.attachedSheet != nil {
            return choice.answer(.dismissed)
        }
        let alert = NSAlert()
        alert.messageText = "\(host) asks for a certificate"
        alert.informativeText = "Choose the certificate to identify yourself to this site. It is sent only if you continue."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
        // Items made one by one, each tagged with its place: addItem(withTitle:)
        // drops a title already there, and two cards can hold certificates
        // named alike, so the picked row would name another certificate.
        for (index, identity) in found.enumerated() {
            let item = NSMenuItem(title: identity.label, action: nil, keyEquivalent: "")
            item.tag = index
            menu.menu?.addItem(item)
        }
        menu.selectItem(at: 0)
        alert.accessoryView = menu
        ask.alert = alert
        self.pageDialogs.show(alert, over: webView) { answers in
            answers.sink { answer in
                let index = menu.selectedItem?.tag ?? -1
                guard answer == .alertFirstButtonReturn, found.indices.contains(index) else {
                    return choice.answer(.declined)
                }
                choice.answer(.chose(found[index]))
            }
        }
    }

    /// A tab closed, put away or on another page: what it was asked is
    /// taken down and answered with nothing sent. What it cancelled stays
    /// cancelled until you go somewhere yourself (Tab.go, reload): a page
    /// sending itself on to another could otherwise ask again and again.
    /// A tab gone for good: what it cancelled, and a private tab's choices.
    func forgetCertificates(for tab: Tab.ID) {
        prompts.certificateDeclined.remove(tab)
        webPermissions.certificates.chosenInPrivate.removeValue(forKey: tab)
    }

    func dropCertificateAsks(for tab: Tab.ID) {
        let dropping = prompts.certificateAsks.filter { $0.tab == tab }
        guard !dropping.isEmpty else { return }
        prompts.certificateAsks.removeAll { $0.tab == tab }
        dropping.forEach { $0.drop() }
    }
}
