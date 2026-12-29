import AppKit
import Combine
import WebKit

extension Browser {
    /// Without this WebKit refuses every request out of hand, and a page that
    /// asks for the camera simply never gets an answer.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let reply = PageReply<WKPermissionDecision>(dismissed: .deny) { $0.sink(receiveValue: decisionHandler) }
        askedForCapture(webView, origin: origin, frame: frame, type: type, reply: reply)
    }

    /// The camera or microphone, for a tab's page or an extension's popup.
    ///
    /// Remembered for the origin that asked — http://site and https://site,
    /// or another port, are other sites — and never for a private tab, which
    /// leaves nothing behind. An extension's page asking — its popup, or a
    /// frame of its own inside a website (a recorder's camera bubble) — is
    /// named as the extension and remembered for it, never for the site it
    /// sits in: allowing the bubble must not give the site the camera.
    private func askedForCapture(_ webView: WKWebView, origin: WKSecurityOrigin, frame: WKFrameInfo,
                                 type: WKMediaCaptureType, reply: PageReply<WKPermissionDecision>) {
        // A site's remembered grant never applies to an agent.
        if tab(for: webView)?.agent == true { return reply.answer(.deny) }
        if let tab = tab(for: webView), tab.capturePaused {
            let hold = PageReply<Tab.CaptureAction>(dismissed: .deny) { actions in
                actions.sink { [weak self, weak tab, weak webView] action in
                    guard action == .retry, let self, let tab, let webView, self.tab(for: webView) === tab else {
                        return reply.answer(.deny)
                    }
                    self.askedForCapture(webView, origin: origin, frame: frame, type: type, reply: reply)
                }
            }
            tab.holdCapture(hold)
            return
        }
        // An extension capturing, however it went about it: the pill says so.
        pageServices.capture.send(.media(webView, frame))
        let asker = frame.securityOrigin
        let host: String
        let site: String
        if Browser.extensionScheme(asker.protocol) {
            host = Browser.extensionName(asker.host)
            site = "\(asker.protocol.lowercased())://\(asker.host.lowercased())"
        } else {
            host = origin.host.isEmpty ? (tab(for: webView)?.address?.host() ?? "This page") : origin.host
            site = origin.host.isEmpty ? host : "\(origin.protocol)://\(origin.host)" + (origin.port == 0 ? "" : ":\(origin.port)")
        }
        let key = "\(site)|\(type.rawValue)"
        let shy = !webView.configuration.websiteDataStore.isPersistent || (popupTab(for: webView)?.shy ?? false)

        if !shy, type == .cameraAndMicrophone {
            if webPermissions.choices.combinedBlocked(origin: site) { return reply.answer(.deny) }
            if webPermissions.choices.combinedAllowed(origin: site) { return reply.answer(.grant) }
        } else if !shy, let kind = type == .camera ? CaptureChoices.Kind.camera : type == .microphone ? .microphone : nil,
                  let remembered = webPermissions.choices.mediaDecision(kind, origin: site) {
            return reply.answer(remembered ? .grant : .deny)
        }
        // Asked over its own page only, as a page's other questions are (see
        // ask): a tab behind, or the other page of a pair, waits until you go
        // to it, and is asked then — never over the page you are on.
        var wants = Browser.name(for: type)
        if !shy, type == .cameraAndMicrophone {
            if webPermissions.choices.mediaDecision(.camera, origin: site) == true { wants = "microphone" }
            else if webPermissions.choices.mediaDecision(.microphone, origin: site) == true { wants = "camera" }
        }
        let revision = webPermissions.choices.revision(for: "capture." + key)
        // Once answered, pages of the site asking navigator.permissions hear
        // of it (a 'change' event), as in Chrome: Meet's camera and
        // microphone buttons go by that.
        let decision = PageReply<WKPermissionDecision>(dismissed: .deny) { answers in
            answers.sink { value in
                reply.answer(value)
                if !shy, !Browser.extensionScheme(asker.protocol) {
                    Browser.capturePermissionChanged(type, origin: origin)
                }
            }
        }
        ask(from: webView) { actions in
            actions.sink { [weak self] action in
                guard action == .present else { return decision.answer(.deny) }
                guard let self else { return decision.answer(.deny) }
                guard shy || revision == webPermissions.choices.revision(for: "capture." + key) else { return decision.answer(.deny) }
                // One question at a time. A second page asking while the first is
                // still waiting is refused rather than queued behind it.
                guard !permissionBusy else { return decision.answer(.deny) }
                prompts.decide = decision
                // A peek's own page, which isn't in the row: its question goes
                // when it does, or when it is hidden (see followPeek).
                prompts.decideTab = tab(for: webView) ?? peekPage(of: webView)
                prompts.askedAbout = shy ? "" : key
                prompts.askedRevision = shy ? nil : revision
                asking = CaptureAsk(host: host, wants: wants)
            }
        }
    }

    /// navigator.permissions.query({name: 'camera' | 'microphone'}): denied
    /// when Search would refuse the site, prompt otherwise — a site Search
    /// lets straight in included, except on Meet's page (below). WebKit itself says "granted" once the page
    /// has been given that device, and never tells a page "denied" it hasn't
    /// been refused in.
    ///
    /// Not "granted" from the remembered choice alone: WebKit names the
    /// cameras and microphones (enumerateDevices' deviceId and label) only
    /// after a grant in the page, and a page told "granted" — Google Meet,
    /// told it is Chrome — took the blank list for no camera and no
    /// microphone at all, every time the call's page was opened afresh. On
    /// "prompt" it asks, Search lets it straight in, and the names follow
    /// (idea 1440). Any other permission: prompt, as before.
    @objc(_webView:queryPermission:forOrigin:completionHandler:)
    func webView(_ webView: WKWebView, queryPermission name: String, forOrigin origin: WKSecurityOrigin,
                 completionHandler: @escaping (WKPermissionDecision) -> Void) {
        // An extension's own page in a tab: what was answered for the
        // extension (#2122) — "prompt" in a coding agent's tab or a private
        // popup, where askedForCapture neither grants nor remembers.
        if Browser.extensionScheme(origin.protocol) {
            guard tab(for: webView)?.agent != true, !(popupTab(for: webView)?.shy ?? false) else { return completionHandler(.prompt) }
            return completionHandler(extensionPermission(name, origin: origin, in: webView))
        }
        let kind: CaptureChoices.Kind? = name == "camera" ? .camera : name == "microphone" ? .microphone : nil
        guard let kind, !origin.host.isEmpty, !Browser.extensionScheme(origin.protocol),
              tab(for: webView)?.agent != true,
              webView.configuration.websiteDataStore.isPersistent, !(popupTab(for: webView)?.shy ?? false)
        else { return completionHandler(.prompt) }
        let site = "\(origin.protocol)://\(origin.host)" + (origin.port == 0 ? "" : ":\(origin.port)")
        switch webPermissions.choices.mediaDecision(kind, origin: site) {
        case false?: completionHandler(.deny)
        // Granted on Meet's page, told it is Chrome: on "prompt" it waited
        // for a click on each of its buttons before it looked for the
        // camera and microphone, at every call (#1905, idea 1595). Its page
        // has the devices named before Meet lists them (MeetPiP.page).
        // Anywhere else, "prompt": WebKit names no device before the page
        // has one, and a blank list read as none (idea 1440).
        // Meet's own origin only, in Meet's tab: a frame of another site
        // inside Meet's page hears "prompt" as it would anywhere else.
        case true?: completionHandler(prefs.meetPolicy.grants(page: webView.url, asker: site) ? .grant : .prompt)
        case nil: completionHandler(.prompt)
        }
    }

    /// navigator.permissions.query for the camera or microphone from an
    /// extension's own page (its popup, side panel, a tab of its own or a
    /// recording offscreen document): what was answered for the extension,
    /// which askedForCapture keeps under its scheme://id and lets its next
    /// getUserMedia straight in by. It heard "prompt" for ever, so an
    /// extension that waits for "granted" (Shani's popup) asked again at
    /// every open (#2122). The device-name worry of idea 1440 is a site's:
    /// told "granted", an extension's page is let straight in as soon as it
    /// asks, and the names come with that. A private window's, or any other
    /// permission: "prompt", as before.
    func extensionPermission(_ name: String, origin: WKSecurityOrigin, in webView: WKWebView) -> WKPermissionDecision {
        Browser.extensionPermission(name, scheme: origin.protocol, host: origin.host,
                                    persistent: webView.configuration.websiteDataStore.isPersistent,
                                    choices: webPermissions.choices)
    }

    static func extensionPermission(_ name: String, scheme: String, host: String, persistent: Bool,
                                    choices: CaptureChoices) -> WKPermissionDecision {
        let kind: CaptureChoices.Kind? = name == "camera" ? .camera : name == "microphone" ? .microphone : nil
        guard let kind, persistent, extensionScheme(scheme), !host.isEmpty else { return .prompt }
        switch choices.mediaDecision(kind, origin: "\(scheme.lowercased())://\(host.lowercased())") {
        case true?: return .grant
        case false?: return .deny
        case nil: return .prompt
        }
    }

    /// Tells the pages of `origin` that what navigator.permissions says of
    /// the camera or microphone may have changed: WebKit asks again
    /// (queryPermission above) and fires 'change' where it did.
    static func capturePermissionChanged(_ type: WKMediaCaptureType, origin: WKSecurityOrigin) {
        let selector = NSSelectorFromString("_permissionChanged:forOrigin:")
        let web: AnyObject = WKWebView.self
        guard web.responds(to: selector) else { return }
        let names: [String] = type == .camera ? ["camera"] : type == .microphone ? ["microphone"] : ["camera", "microphone"]
        for name in names { _ = web.perform(selector, with: name as NSString, with: origin) }
    }

    /// WebKit's private delegate lets Search ask before opening the system picker.
    /// Extension pages use separate delegates.
    ///
    /// A peek asks too, over itself, as it does for the camera: a Meet link
    /// from a pinned Calendar or Gmail opens in one, and its call was
    /// refused without a word, so Meet sent you looking for a setting.
    @objc(_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:)
    func askedToShareScreen(_ webView: WKWebView, origin: WKSecurityOrigin, frame: WKFrameInfo,
                            systemAudio: Bool, decisionHandler: @escaping (Int) -> Void) {
        if tab(for: webView)?.agent == true { return decisionHandler(0) }
        let peek = peekPage(of: webView)
        guard prompts.decideDisplay == nil, prompts.decide == nil,
              let tab = (tabs + parkedTabs).first(where: { $0.built === webView }) ?? peek
        else { return decisionHandler(0) }
        let request = UUID()
        prompts.displayRequest = request
        prompts.displayTab = tab
        prompts.decideDisplay = PageReply(dismissed: 0) { $0.sink(receiveValue: decisionHandler) }
        let asker = frame.securityOrigin
        let host = origin.host.isEmpty ? (tab.address?.host() ?? "This page") : origin.host
        let named = Browser.extensionScheme(asker.protocol) ? Browser.extensionName(asker.host) : host
        // Recheck ownership when a background tab's question is shown.
        prompts.displayHeld = ask(from: webView) { actions in
            actions.sink { [weak self, weak webView] action in
                guard let self, prompts.displayRequest == request else { return }
                guard action == .present else { return cancelDisplay() }
                let onScreen = activeID == tab.id || (peekTab === tab && peekInFront)
                guard let webView, onScreen, tab.built === webView, prompts.decide == nil else { return cancelDisplay() }
                asking = CaptureAsk(host: named, wants: "screen", screen: true, sound: systemAudio)
            }
        }
    }

    /// An extension's own scheme, today's or the one it had before.
    static func extensionScheme(_ scheme: String) -> Bool {
        ["chrome-extension", "webkit-extension"].contains(scheme.lowercased())
    }

    /// An extension by the name it shows, for a question it asks.
    static func extensionName(_ id: String) -> String {
        if #available(macOS 15.4, *), let found = Extensions.front.installed.first(where: { $0.id.lowercased() == id.lowercased() }) {
            return found.name
        }
        return "An extension"
    }

    /// A page asking where you are. WebKit asks this through a delegate
    /// method that isn't public on the Mac; unanswered, every page is refused.
    ///
    /// Only the page on screen, and only for itself: the tab in front, and
    /// the page's own origin or a frame of that same origin. WebKit already
    /// keeps frames from elsewhere out unless the page lets them in
    /// (allow="geolocation"); here they don't get to borrow the page's
    /// answer at all. Remembered per origin, as the camera is, and never for
    /// a private tab.
    @objc(_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func askedForLocation(
        _ webView: WKWebView,
        origin: WKSecurityOrigin,
        frame: WKFrameInfo,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        if tab(for: webView)?.agent == true { return decisionHandler(.deny) }
        let give = PageReply<WKPermissionDecision>(dismissed: .deny) { answers in
            answers.sink { decision in
                guard Store.testing else { return decisionHandler(decision) }
                Browser.locationAnswered = decision == .grant ? "granted" : "denied"
                decisionHandler(.deny)
            }
        }
        // WebKit names the page's origin for a frame it let in, whoever the
        // frame is: the frame's own is what counts.
        let site = Browser.origin(origin.protocol, origin.host, origin.port)
        let asker = frame.securityOrigin
        guard let tab = tab(for: webView), tab.id == activeID, !origin.host.isEmpty,
              let page = webView.url, let scheme = page.scheme, let host = page.host(),
              site == Browser.origin(scheme, host, page.port ?? 0),
              Browser.origin(asker.protocol, asker.host, asker.port) == site
        else { return give.answer(.deny) }
        let key = "\(site)|location"
        if !tab.shy, let remembered = defaults.object(forKey: "capture." + key) as? Bool {
            return give.answer(remembered ? .grant : .deny)
        }
        // One question at a time, as for the camera.
        guard !permissionBusy else { return give.answer(.deny) }
        prompts.decide = give
        prompts.decideTab = tab
        prompts.askedAbout = tab.shy ? "" : key
        prompts.askedRevision = tab.shy ? nil : webPermissions.choices.revision(for: "capture." + key)
        let named = Browser.extensionScheme(origin.protocol) ? Browser.extensionName(origin.host) : origin.host
        asking = CaptureAsk(host: named, wants: "location", once: true, keeps: !tab.shy)
    }

    /// A page asking to send notifications. Asked over its own page, as the
    /// camera is, and only for the page's own origin; kept per origin under
    /// the same "capture." keys, so Forget choices takes it back. A private
    /// tab, or Settings › Privacy's switch off, is refused without a card.
    @objc(_webView:requestNotificationPermissionForSecurityOrigin:decisionHandler:)
    func askedForNotifications(_ webView: WKWebView, origin: WKSecurityOrigin, decisionHandler: @escaping (Bool) -> Void) {
        if tab(for: webView)?.agent == true { return decisionHandler(false) }
        let site = Browser.origin(origin.protocol, origin.host, origin.port)
        guard prefs.siteNotifications, let tab = tab(for: webView), !tab.shy, webView.configuration.websiteDataStore.isPersistent,
              !origin.host.isEmpty,
              let page = webView.url, let scheme = page.scheme, let host = page.host(),
              Browser.origin(scheme, host, page.port ?? 0) == site
        else { return decisionHandler(false) }
        if let remembered = defaults.object(forKey: SiteNotifications.key(site)) as? Bool { return decisionHandler(remembered) }
        let revision = webPermissions.choices.revision(for: "capture.\(site)|notifications")
        ask(from: webView) { actions in
            actions.sink { [weak self] action in
                guard action == .present else { return decisionHandler(false) }
                guard let self else { return decisionHandler(false) }
                guard revision == webPermissions.choices.revision(for: "capture.\(site)|notifications") else { return decisionHandler(false) }
                guard !permissionBusy else { return decisionHandler(false) }
                prompts.decide = PageReply(dismissed: .deny) { answers in
                    answers.sink { [notifications = self.webPermissions.notifications] decision in
                        if decision == .grant { notifications().authorize() }
                        decisionHandler(decision == .grant)
                    }
                }
                prompts.decideTab = tab
                prompts.askedAbout = "\(site)|notifications"
                prompts.askedRevision = revision
                asking = CaptureAsk(host: origin.host, wants: "notifications")
            }
        }
    }

    /// A site framed in another asking for its own cookies and website
    /// data there (document.requestStorageAccess, after a click in the
    /// frame): Teams' Shared tab is SharePoint's page in a frame, and
    /// without its sign-in it says the browser won't let it show. Prevent
    /// cross-site tracking keeps a framed site's cookies from it; WebKit
    /// lets it have them on asking only once it has been visited as a site
    /// of its own, and then asks the app, through a delegate method that
    /// isn't public. Unanswered, the page's request never settled at all
    /// (idea 745). Asked over its own page as the camera is, as Safari asks;
    /// WebKit keeps a yes for that pair of sites itself, so nothing is kept
    /// here, and Prevent cross-site tracking stays as it is for every other
    /// site and frame. A coding agent's tab is refused.
    @objc(_webView:requestStorageAccessPanelForDomain:underCurrentDomain:completionHandler:)
    func askedForStorageAccess(_ webView: WKWebView, domain: String, under current: String,
                               completionHandler: @escaping (Bool) -> Void) {
        // Only a page of this window's own: a tab, in this space or another,
        // or its peek. A small window's page (Little.swift) has this window
        // as its delegate but no card of its own, and its question would come
        // up over this window and outlive it: refused.
        func owner() -> Tab? { anyTab(for: webView) ?? peekPage(of: webView) }
        guard let asker = owner(), !asker.agent else { return completionHandler(false) }
        guard !domain.isEmpty, !current.isEmpty, domain != current else { return completionHandler(false) }
        ask(from: webView) { actions in
            actions.sink { [weak self, weak webView] action in
                guard action == .present else { return completionHandler(false) }
                guard let self, !permissionBusy, let webView,
                      let tab = owner(), !tab.agent,
                      // Still the site that asked: a question held for a tab
                      // behind is asked when you go to it, and the tab may have
                      // gone elsewhere meanwhile.
                      let host = webView.url?.host()?.lowercased(),
                      host == current.lowercased() || host.hasSuffix("." + current.lowercased())
                else { return completionHandler(false) }
                prompts.decide = PageReply(dismissed: .deny) { answers in
                    answers.map { $0 == .grant }.sink(receiveValue: completionHandler)
                }
                prompts.decideTab = tab
                prompts.askedAbout = ""
                prompts.askedRevision = nil
                asking = CaptureAsk(host: domain, wants: "cookies", under: current)
            }
        }
    }

    /// "scheme://host[:port]", the way an origin is kept for its answers.
    static func origin(_ scheme: String, _ host: String, _ port: Int) -> String {
        let scheme = scheme.lowercased(), host = host.lowercased()
        let standard = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
        return "\(scheme)://\(host)" + (port == 0 || standard ? "" : ":\(port)")
    }

    private static func name(for type: WKMediaCaptureType) -> String {
        switch type {
        case .camera: return "camera"
        case .microphone: return "microphone"
        case .cameraAndMicrophone: return "camera and microphone"
        @unknown default: return "camera and microphone"
        }
    }
}
