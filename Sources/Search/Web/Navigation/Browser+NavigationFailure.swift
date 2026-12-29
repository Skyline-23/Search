import AppKit
import WebKit

extension Browser {
    /// The page has drawn something: a view kept out of sight until now, so
    /// as not to show the white it starts as, comes in. WebKit calls this only
    /// on a view asked to — see `PageView.holdForFirstFrame()`.
    @objc(_webView:renderingProgressDidChange:)
    func webView(_ webView: WKWebView, renderingProgressDidChange events: UInt) {
        guard events & PageView.firstFrame != 0 else { return }
        // Dark pages: a page's first frame is what it looks like, and it is
        // shown once it has been looked at (PageView.showFirstFrame(after:)).
        // The peek's and a small window's too, which are no tab of the row's.
        let tab = popupTab(for: webView)
        let look: (@escaping () -> Void) -> Void = { [weak self] done in
            guard let self, let tab else { return done() }
            self.duskLook(tab, then: done)
        }
        if let page = webView as? PageView { page.showFirstFrame(after: look) } else { look {} }
    }

    /// The document is in, DOMContentLoaded (PageView.documentIn). WebKit
    /// tells a navigation delegate that has this method.
    @objc(_webView:navigationDidFinishDocumentLoad:)
    func webView(_ webView: WKWebView, navigationDidFinishDocumentLoad navigation: WKNavigation?) {
        (webView as? PageView)?.documentIn = true
        // Its icon now, if it names one, rather than once its last picture
        // is in: asked again then (didFinish), for a page that didn't.
        if let tab = anyTab(for: webView) { pageServices.display.icons.fetch(for: tab, early: true) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A page with nothing to lay out never has a first frame. Done is
        // done, and it is shown.
        (webView as? PageView)?.showFirstFrame()
        pageServices.sessions.cookies.pageFinished(in: webView.configuration.websiteDataStore)
        // A peek's or a small window's page, looked at again once it is in,
        // as a tab's is below; the rest is for the row's tabs only.
        if anyTab(for: webView) == nil, let shown = popupTab(for: webView) { duskLook(shown) }
        guard let tab = anyTab(for: webView), let url = tab.address else { return }
        if let response = tab.remoteMarkdownResponse {
            tab.remoteMarkdownResponse = nil
            Task { await RemoteMarkdown.display(in: webView, response: response) }
        }
        tab.readPullRequestStatus(enabled: prefs.showsPullRequestStatus)
        if ownBoxWatch?.tab == tab.id { watchOwnBox(tab) }
        let typed = tab.finishTypedAddress(navigation)
        tab.uncover()
        // And again once it has all come in, for a page that drew its look
        // late, or never had a first frame to say so.
        duskLook(tab)
        // The find bar still open over a page that has just come in: look
        // for the same words on it.
        if tab.id == activeID, finding, findSession.requests.spec == nil,
           !needle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            look(forward: true)
        }
        tellStore(tab)
        // A page that arrived after a password went out: did the sign-in take?
        tab.settleSignIn()
        // A page in a language you always translate, or one that slept
        // translated (Translate.swift). Nothing at all while it's off.
        tab.translateIfWanted()
        // The icon is asked for whether or not the tab is showing one: it may
        // be turned on a moment later, and a tab that then has to wait for a
        // fetch looks broken.
        pageServices.display.icons.fetch(for: tab)
        guard !tab.shy, !tab.bench else { return }
        history(of: tab).record(url, title: tab.title)
        // An address you typed that sent you to another site — twitter.com
        // to x.com — is kept too, as Chrome keeps it, so its first letters
        // finish it next time: otherwise only the site it went to was ever
        // in History, and "tw" never became twitter.com again.
        if let typed, History.stripped(typed.host() ?? "") != History.stripped(url.host() ?? "") {
            history(of: tab).record(typed, title: tab.title)
        }
        // A site's home page that says where its search is (OpenSearch):
        // with Search a site on, it joins the list (see LearnedSites.learn).
        if prefs.searchesSites, profileID == Profile.personalID, url.scheme == "https", url.path.isEmpty || url.path == "/" {
            let sites = pageServices.learnedSites
            let visit = sites.generation
            webView.evaluateInSearch(SiteSearch.lookup) { [weak sites] value in
                guard let text = value as? String, let description = URL(string: text) else { return }
                Task { @MainActor [weak sites] in await sites?.learn(from: url, description: description, since: visit) }
            }
        }
    }

    func fail(_ webView: WKWebView, _ error: Error, provisional: Bool = false) {
        // A peek and a small window keep no row in this browser; their
        // pages still say what happened in place of the page (Peek.swift).
        let tab = tab(for: webView) ?? littleTab(for: webView) ?? peekPage(of: webView)
        tab?.uncover()
        let nsError = error as NSError
        let code = nsError.code
        // Cancelled is not a failure: it's what a redirect, a stopped load, or
        // a second Return in quick succession looks like from here.
        guard code != NSURLErrorCancelled else { return }
        // Nor is a page that turned into a download: WebKit ends that
        // navigation with "frame load interrupted" (102) while the file goes
        // on arriving. Answered as a failure, it covered the page with "The
        // page didn't load" over a download that had worked — clicked again,
        // it downloaded again.
        guard !(nsError.domain == "WebKitErrorDomain" && code == 102) else { return }
        // Nor is a video or sound file opened as a page: WebKit's own player
        // takes it over and ends the load with "plug-in handled load" (204),
        // as in Safari, while the video plays. Answered as a failure, it
        // covered the playing video with "The page didn't load".
        guard !(nsError.domain == "WebKitErrorDomain" && code == 204) else { return }
        // A load that died the way a sign-in network's do (held, dropped, or
        // answered with a certificate that isn't the site's): worth one look
        // at whether the Wi-Fi wants a sign-in (CaptivePortal; nothing when off).
        if nsError.domain == NSURLErrorDomain, CaptivePortal.looksLikeGateway(code) {
            webPermissions.portal.checkNow()
        }
        // A page that never arrived: the tab says where it was going, as
        // WebKit's error has it (idea 1080), before the failure goes up.
        if provisional { tab?.failed(at: nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL) }
        // A site that couldn't be found may be there a moment later: tried
        // again by itself, as Chrome does, and said honestly (DNSRetry).
        // So is one cut off before it came, or that found no network.
        if let tab, nsError.domain == NSURLErrorDomain, let reason = DNSRetryPolicy.reason(code),
           provisional || reason == .lookup,
           let failing = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? tab.failedAt {
            let history = history(of: tab)
            tab.failure = tab.dnsRetry.failed(failing, reason) { host in
                (history.visits(to: [host])[host] ?? 0) > 0
            }
            return
        }
        tab?.dnsRetry.stop()
        // Typed with no scheme and sent to https:// by the field: a site
        // with nothing working there is tried over http:// once, as a link
        // to it would be with Try HTTPS first, rather than stopping at
        // "isn't secure" or "refused" (#2618).
        if provisional, let tab, let guess = tab.httpsGuess {
            tab.httpsGuess = nil
            if let plain = HTTPSGuess.fallback(failing: nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
                                               guess: guess, domain: nsError.domain, code: code) {
                tab.go(to: plain)
                return
            }
        }
        // A page that arrived and lost its connection before the last of
        // its document came: WebKit has shown and run what did come, and
        // ends the load with didFail (-1005 for a dropped connection). A
        // page with something on it stays, as in Safari and Chrome; covered
        // with "No connection.", a YouTube page went on playing under it
        // until a reload (several videos opened in new tabs at once).
        if !provisional, let tab, let web = tab.built, web === webView {
            let document = tab.documentGeneration
            let said = message(for: code)
            web.evaluateInSearch(CutShort.script) { [weak tab] value in
                guard let tab, tab.built === web, tab.documentGeneration == document, tab.failure == nil else { return }
                if !CutShort.keepsPage(value) { tab.failure = said }
            }
            return
        }
        tab?.failure = message(for: code)
    }

    /// A load the test asked to fail on its lookup (DNSRetry.testFailures):
    /// refused, then failed as WebKit would have failed it.
    func failForTest(_ webView: WKWebView, _ url: URL) {
        DispatchQueue.main.async { [weak self, weak webView] in
            guard let self, let webView else { return }
            let error = NSError(domain: NSURLErrorDomain, code: DNSRetry.testCode,
                                userInfo: [NSURLErrorFailingURLErrorKey: url])
            self.fail(webView, error, provisional: true)
        }
    }

    private func message(for code: Int) -> String {
        switch code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return DNSRetryPolicy.gaveUp
        case NSURLErrorNotConnectedToInternet:
            return DNSRetryPolicy.offline
        case NSURLErrorNetworkConnectionLost:
            return DNSRetryPolicy.lost
        case NSURLErrorTimedOut:
            return "The site took too long to answer."
        case NSURLErrorCannotConnectToHost:
            return "The site refused the connection."
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted:
            return "The connection isn't secure."
        default:
            return "The page didn't load."
        }
    }
}
