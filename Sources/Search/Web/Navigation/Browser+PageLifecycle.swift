import WebKit

extension Browser {
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let page = tab(for: webView)
        page?.extensionReturn.finished(navigation)
        _ = page?.finishTypedAddress(navigation)
        fail(webView, error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        if let view = webView as? PageView, view.pendingPage === navigation { view.pendingPage = nil }
        let page = tab(for: webView)
        page?.extensionReturn.finished(navigation)
        _ = page?.finishTypedAddress(navigation)
        fail(webView, error, provisional: true)
    }

    /// A page asking to close itself.
    ///
    /// Signing in with Google — or with anything using OAuth — happens in a
    /// window the page opens, and that window calls close() when it is done.
    /// With nobody listening for it, what is left behind is a tab holding the
    /// blank page the flow ended on: nothing to look at, and nothing for
    /// reload to fetch, because there is no longer an address to fetch.
    func webViewDidClose(_ webView: WKWebView) {
        // A peek's page, in no row: closing it puts that peek away. In
        // front, the one under comes forward; under it, or in a stack
        // waiting on its tab, it goes and the stack closes over it.
        if let page = peekPage(of: webView) {
            removePeekPage(page)
            return
        }
        guard let tab = tab(for: webView) else {
            // A small window's page, in no row: its window goes, as a pop-up
            // window's does, and closing it closes the page, so its opener
            // sees it closed (#1145). Left alone, the window stayed on the
            // blank page a sign-in ended on.
            if let page = littleTab(for: webView), let little = windows.littleWindows.holding(page.id) { little.close() }
            return
        }
        // A popup window is the one page it opened: when that
        // page closes itself (a sign-in, once done), the
        // window goes too, as in Chrome, instead of staying on a blank tab.
        if isPopup, tabs.count == 1 {
            window?.close()
            return
        }
        // A tab you opened yourself is not the page's to close. WebKit lets
        // a page close any tab whose history is one page long, and a sign-in
        // that comes back by redirects leaves exactly that: everyday.app's
        // Sign in with Apple lands on a page that calls close() whether or
        // not a script opened it, and the tab went before the page had kept
        // the sign-in or gone on to the app (#1251). Only a tab a page
        // opened (it has an opener) closes itself.
        guard tab.opener != nil else { return }
        // Back to whoever opened it, so you land where you started the sign-in
        // rather than wherever the row happens to put you.
        if let opener = tab.opener, let home = tabs.first(where: { $0.id == opener }) {
            select(home)
        }
        tab.pin = nil
        close(tab)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        pageServices.midi.reset(webView)
        if let view = webView as? PageView, view.pendingPage === navigation { view.pendingPage = nil }
        pageServices.sessions.cookies.activity(in: webView.configuration.websiteDataStore)
        // Another page now: what the one before was asked goes with it.
        // (Not at the start of a load: WebKit opens the connection before
        // that, and its certificate question would be taken down under you.)
        if let tab = certificateTab(for: webView) { dropCertificateAsks(for: tab.id) }
        // One came: the next empty answer is worth asking again for too.
        transfers.emptyAnswerRetried[ObjectIdentifier(webView)] = nil
        // A page arrived: the typed guess is spent (HTTPSGuess).
        anyTab(for: webView)?.httpsGuess = nil
        if websitePopup { cancelCapture() }
        popupTab(for: webView)?.popupGesture.clear()
        guard let tab = tab(for: webView) else {
            // A page that arrived in a tab of another space, a link's still
            // loading as you went there: the tab's page is this one all the
            // same. Left without its address, its first download later took
            // it for a tab opened just for the file, and closed it.
            parkedTabs.first { $0.built === webView }?.didCommit()
            // A small window's page came: what failed before it is over.
            littleTab(for: webView)?.failure = nil
            // A peek or a small window opens at the size the site has, or
            // the one in Settings, as a tab does: neither is in the row,
            // and both opened at 100% (#691).
            if let page = peekPage(of: webView) ?? littleTab(for: webView) {
                // Passkeys check the committed page, including here where
                // the tab has no row yet (#1263).
                page.didCommit()
                page.applyRememberedZoom()
            }
            return
        }
        columnMotion.resetEdge()
        tab.didCommit()
        // A page arriving while the sign-in bar is up: the sign-in page itself,
        // or the first page after it. One look, a moment later (CaptivePortal).
        webPermissions.portal.learn(from: webView.url, in: tab.id)
        if webPermissions.portal.portalURL != nil { webPermissions.portal.checkSoon() }
        // Dark pages: a view that has drawn before, now on a site not
        // measured yet (a link followed from a results page), is held unseen
        // again until its first frame has been looked at, as a new view is.
        // Left showing, a light page stayed white until it had finished
        // loading, half a second and more. No darkening came into this
        // document, so it isn't darkened.
        if pageServices.display.appearance.unsure(Dusk.host(of: webView.url)), let page = webView as? PageView, !page.unpainted {
            if tab.dusked { tab.dusked = false; pageServices.display.appearance.heard() }
            page.holdForFirstFrame()
        }
        // A new document has a picker of its own, asleep: pointing ends with
        // the page it was in. Left on, the hint stayed up over a page that
        // took no picks, and the next ⇧⌘H put away what seemed not there.
        if picking === tab { stopHiding() }
        // A page that went somewhere else starts a new run of links.
        if linkRun?.opener == tab.id { linkRun = nil }
        tab.extensionReturn.finished(navigation)
        if tab.id == tabInFront?.id { invalidateFindPage(retryOnActiveTab: false) }
        if tab.id == activeID { linkStatus.dismiss() }
        tab.failure = nil
        tab.typing = false
        // Whatever you last set this site to, before it draws a single frame
        // at the wrong size.
        tab.applyRememberedZoom()
        // A tab waking from sleep: the new document is in, and a moment
        // after it is on screen the picture of the old one can go. Its first
        // frame takes it off sooner (see Tab.build); this is for the page
        // that has none, or whose first frame comes later than this.
        tab.uncover(after: 0.45)
    }

    /// Where the window is, for a page asking `window.outerWidth`,
    /// `outerHeight`, `screenX` and `screenY`. Unanswered, WebKit tells it a
    /// window of no size at the bottom of the screen, and Google Docs, on a
    /// Safari before 26.4, takes `outerWidth / innerWidth` for the browser's
    /// zoom: from 0 it took the smallest it knows, a quarter, and drew the
    /// document at a quarter of the screen's sharpness (#666). Safari answers
    /// with its window. This answers with the window as tall as it is, but
    /// only as wide as the page: the column beside a page is no chrome of
    /// Safari's, and with it counted `outerWidth - innerWidth` passed 160,
    /// which Discord reads as DevTools docked open and signs you out (#916).
    @objc(_webView:getWindowFrameWithCompletionHandler:)
    func webView(_ webView: WKWebView, getWindowFrameWithCompletionHandler done: @escaping (CGRect) -> Void) {
        done(windowFrame(for: webView))
    }

    /// The window a page reads as its own: the one it is in, or, a tab's page
    /// kept out of it behind the tab in front, this browser's. A page that
    /// loads there still has the width it was shown at, and Docs would take
    /// that over nothing, and keep the quarter for as long as the page lives.
    func windowFrame(for webView: WKWebView) -> CGRect {
        let shown: WKWebView? = webView.window != nil ? webView
            : (active?.web.window != nil ? active?.web : nil)
        guard let shown, let frame = shown.window?.frame else { return window?.frame ?? .zero }
        // The page's own width, at its own place across; the window's height
        // and place down, as the bars over a page are the browser's chrome.
        let page = shown.convert(shown.bounds, to: nil)
        guard page.width > 0 else { return frame }
        return CGRect(x: frame.minX + page.minX, y: frame.minY, width: page.width, height: frame.height)
    }
}
