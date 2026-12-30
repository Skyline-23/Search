import SwiftUI
import WebKit

extension Browser: WKNavigationDelegate {
    /// Every navigation is decided in `decide` below; this form of the
    /// question also hands over the page's preferences, the only place a
    /// site allowed to play sound by itself can say so (see Autoplay). Only
    /// a page that is allowed to load, in the tab's own frame, is touched.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        let autoplay = Autoplay(settings: defaults)
        decide(webView, action) { [weak self] policy in
            if policy == .allow, action.targetFrame?.isMainFrame == true, let page = webView as? PageView {
                page.startsNewPage = action.navigationType != .backForward && action.navigationType != .reload
            }
            // Revoke before WebKit can run the old document's unload handlers.
            // A nil target is a new window, not this tab leaving its document,
            // and a jump to a #fragment of the same page keeps it: the click
            // is still the page's (see PopupGesture.leavesDocument).
            if policy == .allow, action.targetFrame?.isMainFrame == true,
               PopupGesture.leavesDocument(to: action.request.url, from: webView.url,
                                           reload: action.navigationType == .reload, method: action.request.httpMethod) {
                self?.popupTab(for: webView)?.popupGesture.clear()
            }
            // Where the tab's own frame is going, and how: a site that
            // can't be found is tried again only for a plain GET (DNSRetry).
            if policy == .allow, action.targetFrame?.isMainFrame == true, let url = action.request.url,
               let tab = self?.tab(for: webView) ?? self?.littleTab(for: webView) {
                tab.dnsRetry.going(to: url, method: action.request.httpMethod,
                                   form: [.formSubmitted, .formResubmitted].contains(action.navigationType))
                // The typed guess is only for its own load: a link, a form
                // or another site started in the meantime never falls back
                // to http:// on its behalf (HTTPSGuess, #2618).
                if let guess = tab.httpsGuess,
                   action.navigationType != .other || action.request.httpMethod?.uppercased() ?? "GET" != "GET"
                    || url.scheme?.lowercased() != "https" || url.host()?.lowercased() != guess.host()?.lowercased()
                    || url.port != guess.port {
                    tab.httpsGuess = nil
                }
                if let code = tab.services.retries.probe?.next(url) {
                    decisionHandler(.cancel, preferences)
                    self?.failForTest(webView, url, code: code)
                    return
                }
            }
            if policy == .allow, action.targetFrame?.isMainFrame ?? true, let url = action.request.url {
                let shy = self?.tab(for: webView)?.shy == true || !webView.configuration.websiteDataStore.isPersistent
                autoplay.apply(to: preferences, for: url, shy: shy,
                               made: webView.configuration.mediaTypesRequiringUserActionForPlayback)
                PrivacySignal.apply(to: preferences, on: self?.prefs.sendsPrivacySignal ?? true, shy: shy)
                HTTPSFirst.apply(to: preferences, for: url, on: self?.prefs.triesHTTPSFirst ?? true)
            }
            decisionHandler(Browser.staying(policy), preferences)
        }
    }

    /// WebKit's allow, kept in Search (#2159): a plain `.allow` lets WebKit
    /// hand a page whose site has an app of its own — a web app added to the
    /// Dock from Safari — to that app, without asking, even on a redirect.
    /// A page the window let load stays in it, as in Safari, Chrome and Arc;
    /// a link from another app still goes wherever macOS sends it. WebKit's
    /// _WKNavigationActionPolicyAllowWithoutTryingAppLink, the one after
    /// `.download`; any other answer is passed on as it was.
    nonisolated static func staying(_ policy: WKNavigationActionPolicy) -> WKNavigationActionPolicy {
        guard policy == .allow else { return policy }
        return WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.download.rawValue + 1) ?? policy
    }

    /// Links the window has no business showing — mail, calls, an app's own
    /// scheme — are handed to whoever does own them.
    private func decide(
        _ webView: WKWebView,
        _ action: WKNavigationAction,
        decisionHandler: (WKNavigationActionPolicy) -> Void
    ) {
        // A coding agent's tab stays on the web: no file to download, none of
        // Search's own pages, no file:// and no link handed to another app,
        // whoever asked — the agent, the page, or a link it clicked.
        if tab(for: webView)?.agent == true,
           action.shouldPerformDownload || !(action.request.url.map(AgentRules.mayLoad) ?? true) {
            AgentControl.log.notice("a page in an agent's tab was kept from going somewhere")
            decisionHandler(.cancel)
            return
        }
        // "Download Image" from the page's own context menu and a link with
        // the `download` attribute arrive as an ordinary-looking action with
        // this one flag set. ("Download Linked File" doesn't come this way:
        // see contextMenuDidCreateDownload below.) Answered
        // with `.allow`, as anything else here was, WebKit tries to load it
        // as if it were the next page — nowhere for that to go, so nothing
        // happens and nothing says why. `.download` is what turns it into
        // the `WKDownload` that `didBecome download:` below already knows
        // what to do with.
        guard !action.shouldPerformDownload else {
            decisionHandler(.download)
            return
        }
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.allow)
            return
        }

        // A sign-in sent by the page's own script, which the page's side of
        // Forms.swift never hears about: no submit event, no button. The
        // policy question still comes, while the boxes are still filled.
        if action.navigationType == .formSubmitted, action.sourceFrame.isMainFrame,
           action.targetFrame?.isMainFrame == true {
            tab(for: webView)?.formSent()
        }

        // An extension's OAuth sign-in coming back: the address is the
        // answer, handed to the extension, and never loaded.
        if ExtensionAuth.intercept(url, mainFrame: action.targetFrame?.isMainFrame == true, browser: self, from: webView)
            || ExtensionAuth.handOver(url, mainFrame: action.targetFrame?.isMainFrame == true, browser: self, from: webView)
            || ((AI.shipped || Store.testing) && url.path == AISignIn.callback.path
                && windows.assistance.account.signIn.intercept(url, mainFrame: action.targetFrame?.isMainFrame == true,
                                                                in: tab(for: webView), browser: self)) {
            decisionHandler(.cancel)
            return
        }

        // 0.0.0.0, as a dev server prints it: this Mac, as localhost (see
        // Address.reachable). Bare youtube.com goes straight to www.youtube.com
        // (see Address.canonical). Only the page itself; a frame goes nowhere.
        if action.targetFrame?.isMainFrame == true,
           let rewritten = Address.reachable(url)
            ?? ((action.request.httpMethod ?? "GET").uppercased() == "GET" ? Address.canonical(url) : nil) {
            decisionHandler(.cancel)
            webView.load(URLRequest(url: rewritten))
            return
        }

        // An extension's rule sending a site to one of its pages (Norma's
        // block page): that page needs another view too.
        if #available(macOS 15.4, *), routeRuleRedirect(action, from: webView) {
            decisionHandler(.cancel)
            return
        }

        // A website returning to a public extension page needs another view.
        if #available(macOS 15.4, *), routeExtensionReturn(action, from: webView) {
            decisionHandler(.cancel)
            return
        }

        // An extension's page sending its own tab to a website (see
        // replace(_:going:)).
        if #available(macOS 15.4, *), ["http", "https"].contains(scheme),
           action.targetFrame?.isMainFrame ?? true,
           webView.url?.scheme == Extensions.scheme,
           let tab = tab(for: webView) {
            decisionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in self?.replace(tab, going: url) }
            return
        }

        // ⌘-click opens beside this tab and leaves you where you are; ⌘⇧-click
        // takes you with it.
        //
        // The middle button is not judged here. WebKit hands the browser a
        // navigation action for a ⌘-click and none at all for a middle one,
        // and where it does report a button it answers with a mask — 1 left,
        // 2 right, 4 middle — so a check for 2 here would have meant the right
        // button, not the middle (see MiddleRelay, which is where the middle
        // button is answered).
        //
        // Should a WebKit ever hand one over for the middle button after all,
        // it is cancelled: MiddleRelay has already opened the link in a tab of
        // its own, and letting this one through would take the page there too.
        if action.navigationType == .linkActivated, action.buttonNumber == 4 {
            decisionHandler(.cancel)
            return
        }
        // The chosen modified click: a peek at the link, over this
        // page (see Peek.swift). Over the peek in front too, as another
        // peek: the link goes on top of the one being read rather than in a
        // tab the peek would cover.
        if prefs.peeksLinks, action.navigationType == .linkActivated,
           ["http", "https"].contains(scheme),
           prefs.peekClick.modified,
           action.modifierFlags.intersection([.shift, .command, .option, .control]) == prefs.peekClick.flags,
           let from = tab(for: webView) ?? peekPage(of: webView),
           from === peekTab || !peekInFront {
            decisionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in self?.peek(url, from: from) }
            return
        }
        // ⌥ alone on a link, with Settings › Keyboard & Mouse saying so: the
        // link beside this page, as its menu's Open Link in Split View puts
        // it. Off, it goes on as a plain click, as before (Safari downloads
        // it). ⌥ with ⇧ or ⌘ is a peek's or a ⌘-click's, never this. Only
        // from a tab in the row, as a peek is.
        if prefs.optionClickSplits, prefs.splitView, action.navigationType == .linkActivated,
           ["http", "https"].contains(scheme),
           action.modifierFlags.intersection([.shift, .command, .option, .control]) == .option,
           let from = tab(for: webView), !peekInFront {
            decisionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in self?.openLinkBeside(url, from: from) }
            return
        }
        // A plain click in a pin, with Settings › Spaces & Pins › Links from
        // pinned tabs open in a new tab on: the page in a tab of its own
        // among the loose ones, and the pin stays where it is (idea 1039).
        // Before the peek: asked for, it takes links elsewhere too.
        if prefs.pinLinksOpenTabs, action.navigationType == .linkActivated,
           action.targetFrame?.isMainFrame == true,
           action.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           let from = tab(for: webView), from.pin != nil,
           Browser.pinWay(url, from: webView.url, newWindow: false,
                          pinsPeek: prefs.pinsPeek, linksNewTab: true) == .tab {
            decisionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.sendToSpace(url, from: from) else { return }
                self.open(url, foreground: true, from: from, mayWait: true, link: true)
            }
            return
        }
        // A plain click in a pin, on a link to another site: a peek too, when
        // Settings says so (see peeksFromPin). Links into the page's frames
        // are the page's own business. A link the site sends out by way of
        // itself, as Google's results go by google.com/goto, is asked about
        // again at the redirect, still as a click — by then webView.url is
        // already where it is going, so the page it was on is the one in the
        // history.
        if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame == true,
           action.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           let from = tab(for: webView), peeksFromPin(url, in: from, on: webView.backForwardList.currentItem?.url) {
            decisionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in self?.peek(url, from: from) }
            return
        }
        if action.navigationType == .other, action.targetFrame?.isMainFrame == true,
           let from = tab(for: webView), followsPeek(url, in: from) {
            decisionHandler(.cancel)
            return
        }
        // From popupTab, not tab(for:): a peek or a small window is not in
        // the row, and a link from a private one must open private too.
        if action.navigationType == .linkActivated,
           ["http", "https"].contains(scheme),
           action.modifierFlags.contains(.command) {
            openClicked(url, click: action.modifierFlags.contains(.shift) ? .shiftCommand : .command,
                        from: popupTab(for: webView), view: webView)
            decisionHandler(.cancel)
            return
        }

        // The next document gets this site's stylesheet of hidden things,
        // decided here because here is the last moment before it loads.
        // A peek's or a small window's page as well, which is in no row:
        // tab(for:) left it without them, and without the blocker's say
        // for the site, until something else re-armed it (idea 1142).
        if action.targetFrame?.isMainFrame ?? true, let tab = popupTab(for: webView) {
            let host = curtain.host(of: url)
            tab.arm(hiding: curtain.css(on: host), to: url)
            // And the blocker, on or off for where it is going.
            pageServices.loading.shield.tune(tab.contentController ?? webView.configuration.userContentController, for: host)
            // The frames that were told about the last page's darkening go
            // with it.
            tab.duskFrames.removeAll()
            // And the frames that played, and the count to the media keys.
            tab.leaving()
        }

        // chrome-extension: an extension's own pages — options, a side
        // panel, a tab it opened. WebKit serves them; nothing else here does.
        if ["http", "https", "file", "about", "data", "blob", "chrome-extension", "webkit-extension"].contains(scheme) {
            decisionHandler(.allow)
        } else if #available(macOS 15.4, *), scheme == ExtensionSandbox.scheme, action.targetFrame?.isMainFrame == false {
            // An extension page's frame on one of its sandbox pages: served
            // by ExtensionSandbox, which only extension pages' views carry.
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
            handOff(url, scheme: scheme, action: action, from: webView)
        }
    }
}
