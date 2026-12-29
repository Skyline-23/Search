import WebKit

extension Browser {
    // MARK: - the camera and the microphone

    /// A page asking to see or hear you, waiting for an answer. WebKit hands
    /// over a decision handler and holds the page until it is called — so this
    /// keeps the handler and the question together, and never drops either.
    struct CaptureAsk: Equatable, Identifiable {
        let host: String
        let wants: String
        /// Location is also given for this once, and kept only when you say
        /// always; in a private tab it is never kept.
        var once = false
        var keeps = true
        var screen = false
        /// The page also asks for the Mac's own sound with the screen.
        var sound = false
        /// For a frame asking for its cookies: the site of the page it is in.
        var under = ""
        /// When it came up. A page can time a click to land where Allow is
        /// about to be: the card takes none in its first half second.
        var shown = Date()
        var id: String { host + wants }
    }

    /// A card on screen. A screen question held for a tab behind has no card
    /// yet, so it keeps out only another screen question, not the camera,
    /// location or notifications on the tab you are on.
    var permissionBusy: Bool { prompts.decide != nil || asking?.screen == true }
    private(set) static var displayAnswered: Int?

    func allowCapture() { answerCapture(.grant) }
    func allowCaptureOnce() { answerCapture(.grant, keep: false) }
    func denyCapture() { answerCapture(.deny) }

    func shareScreen() { answerDisplay(1) }
    func shareWindow() { answerDisplay(2) }
    func denyShare() { answerDisplay(0) }

    private func answerDisplay(_ decision: Int) {
        guard prompts.decideDisplay != nil, let asking, asking.screen,
              Date().timeIntervalSince(asking.shown) > 0.5 else { return }
        finishDisplay(decision)
    }

    /// A page going away, or going elsewhere: its screen question is refused,
    /// and so is its camera, location or notifications card.
    func cancelDisplay(for webView: WKWebView? = nil) {
        if let webView, prompts.decideTab?.built === webView { settleCapture() }
        guard webView == nil || prompts.displayTab?.built === webView else { return }
        finishDisplay(0)
    }

    private func finishDisplay(_ decision: Int) {
        guard let reply = prompts.decideDisplay else { return }
        prompts.decideDisplay = nil
        prompts.displayRequest = nil
        if let tab = prompts.displayTab, let held = prompts.displayHeld {
            prompts.heldDialogs[tab.id]?.removeAll { $0 === held }
        }
        prompts.displayHeld = nil
        prompts.displayTab = nil
        if asking?.screen == true { asking = nil }
        // A test records the choice without ever opening the system picker.
        if Store.testing { Browser.displayAnswered = decision }
        reply.answer(Store.testing ? 0 : decision)
    }

    /// A page or popup going away must settle its permission callback too,
    /// the screen's included.
    func cancelCapture() {
        cancelDisplay()
        settleCapture()
    }

    /// A camera or microphone question up for this page alone, answered no:
    /// a peek gone out of sight, whose question would pass for another tab's.
    func settleCapture(for tab: Tab) {
        if prompts.decideTab?.id == tab.id { settleCapture() }
    }

    func settleCapture() {
        let pending = prompts.decide
        prompts.decide = nil
        prompts.decideTab = nil
        prompts.askedAbout = ""
        prompts.askedRevision = nil
        asking = nil
        pending?.answer(.deny)
    }

    /// A setting changed while another window was showing this question.
    static func cancelSiteQuestions(keys: Set<String>, including source: Browser) {
        let browsers = source.windows.all + (source.windows.all.contains { $0 === source } ? [] : [source])
        for browser in browsers where !browser.prompts.askedAbout.isEmpty && keys.contains("capture." + browser.prompts.askedAbout) {
            browser.cancelCapture()
        }
    }

    /// Change a site's saved answer and end matching tabs' active capture.
    func setSitePermission(_ value: Bool?, kind: CaptureChoices.Kind, origin: String) {
        let keys = webPermissions.choices.set(value, for: kind, origin: origin)
        Browser.cancelSiteQuestions(keys: keys, including: self)
        if kind == .notifications, value == true { webPermissions.notifications.authorize() }
        webPermissions.notifications.objectWillChange.send()
        guard value == false, kind.media else { return }

        let browsers = windows.all + (windows.all.contains { $0 === self } ? [] : [self])
        let tabs = browsers.flatMap { $0.tabs + $0.parkedTabs + $0.allPeekPages }
            + windows.littleWindows.all.map(\.tab)
        var visited: Set<ObjectIdentifier> = []
        for tab in tabs where !tab.shy {
            guard let web = tab.built, web.configuration.websiteDataStore.isPersistent,
                  visited.insert(ObjectIdentifier(web)).inserted,
                  let url = web.url, let scheme = url.scheme, let host = url.host(),
                  Browser.origin(scheme, host, url.port ?? 0) == origin else { continue }
            if kind == .camera || kind == .cameraAndMicrophone {
                web.setCameraCaptureState(.none) {}
            }
            if kind == .microphone || kind == .cameraAndMicrophone {
                web.setMicrophoneCaptureState(.none) {}
            }
        }
    }

    private func answerCapture(_ decision: WKPermissionDecision, keep: Bool = true) {
        guard let decide = prompts.decide, let asking, Date().timeIntervalSince(asking.shown) > 0.5 else { return }
        if let revision = prompts.askedRevision, revision != webPermissions.choices.revision(for: "capture." + prompts.askedAbout) {
            return cancelCapture()
        }
        var invalidated: Set<String> = []
        // Remembered per site, so a call you take every week asks once.
        if keep, !prompts.askedAbout.isEmpty {
            if let split = prompts.askedAbout.lastIndex(of: "|"),
               let kind = [CaptureChoices.Kind.camera, .microphone, .cameraAndMicrophone, .location, .notifications]
                   .first(where: { $0.suffix == String(prompts.askedAbout[prompts.askedAbout.index(after: split)...]) }) {
                let origin = String(prompts.askedAbout[..<split])
                if kind == .cameraAndMicrophone, decision == .deny {
                    // A combined request can include a device already allowed.
                    // Refuse only the devices for which this prompt asked.
                    for device: CaptureChoices.Kind in [.camera, .microphone]
                    where webPermissions.choices.mediaDecision(device, origin: origin) == nil {
                        invalidated.formUnion(webPermissions.choices.set(false, for: device, origin: origin))
                    }
                } else {
                    invalidated.formUnion(webPermissions.choices.set(decision == .grant, for: kind, origin: origin))
                }
            } else {
                defaults.set(decision == .grant, forKey: "capture." + prompts.askedAbout)
            }
        }
        self.prompts.decide = nil
        prompts.decideTab = nil
        prompts.askedAbout = ""
        prompts.askedRevision = nil
        self.asking = nil
        Browser.cancelSiteQuestions(keys: invalidated, including: self)
        if !invalidated.isEmpty { webPermissions.notifications.objectWillChange.send() }
        decide.answer(decision)
    }

    /// Everything a site has been allowed or refused, for the day you want to
    /// change your mind.
    func forgetCaptureChoices() {
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("capture.") || key.hasPrefix(Grounded.prefix) {
            defaults.removeObject(forKey: key)
        }
        webPermissions.notifications.objectWillChange.send()
        announce("Camera, microphone, location and notification choices forgotten")
    }

    /// What was last answered to a page asking where you are, in a test run
    /// — which never goes on to ask the Mac: that would put macOS's own
    /// question on the screen of whoever is working beside it.
    static var locationAnswered: String?
}
