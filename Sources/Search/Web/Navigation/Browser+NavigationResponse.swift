import AppKit
import Combine
import WebKit

extension Browser {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let page = webView as? PageView {
            page.documentIn = false
            page.pendingPage = page.startsNewPage ? navigation : nil
        }
        cancelDisplay(for: webView)
        // What the page behind asked and is still waiting to ask goes with
        // the page: shown later, it would pass for the next page's question.
        if let tab = anyTab(for: webView) ?? peekPage(of: webView) {
            tab.clearPullRequestStatus()
            prompts.heldDialogs.removeValue(forKey: tab.id)?.forEach { $0.dismiss() }
        }
        guard let navigation else { return }
        guard let tab = tab(for: webView) else { return }
        tab.extensionReturn.started(navigation, at: webView.url)
        // The first navigation after the address was sent is the one it
        // started. Not matched by URL: WebKit writes "https://x.com" as
        // "https://x.com/", and Search itself may send a bare youtube.com
        // to www., so the typed address and webView.url seldom agree.
        if let typed = tab.typedAddress {
            tab.typedAddress = typed.navigation == nil ? (typed.url, typed.at, navigation) : nil
        }
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        pageServices.sessions.cookies.activity(in: webView.configuration.websiteDataStore)
        guard let navigation, let tab = tab(for: webView) else { return }
        let redirect = tab.extensionReturn.redirected(navigation, to: webView.url)
        guard let redirect, #available(macOS 15.4, *),
              handOverExtensionReturn(Extensions.current(redirect.target), source: redirect.source, from: webView, tab: tab)
        else { return }
        webView.stopLoading()
    }

    /// An address for another app — mail, a call, a meeting. The page itself
    /// may ask, or a frame of the page's own site — Zoom's, Teams' and
    /// Slack's "open the app" pages load it into a frame of their own from a
    /// script — or a click inside any frame. A frame from another site that
    /// asks on its own (an advertisement, say) is ignored. And the other app
    /// opens only once you have said so, as in Safari — except a mail or
    /// phone link you just clicked on, which is exactly what it says.
    func handOff(_ url: URL, scheme: String, action: WKNavigationAction, from webView: WKWebView) {
        let clicked = action.navigationType == .linkActivated
        let source: WKFrameInfo? = action.sourceFrame
        let top = webView.url?.host()?.lowercased() ?? ""
        let asker = source?.securityOrigin.host.lowercased() ?? ""
        let ownSite = source?.isMainFrame == true
            || (!top.isEmpty && !asker.isEmpty && Vault.registrable(asker) == Vault.registrable(top))
        // No target frame is a new window asked for: the frame asking is
        // judged, as for any other frame. A frame of another site that was
        // just clicked in is asking for you: SharePoint's Excel and Word, in
        // a frame of officeapps.live.com, hand "Open in Desktop App" over
        // from a script a moment after the click, and it was dropped without
        // a word (idea 1215). Safari asks; so does Search now.
        let clickedIn = source.map { frame in
            popupTab(for: webView)?.popupGesture.takeHandOff(origin: PopupGesture.origin(frame)) ?? false
        } ?? false
        guard action.targetFrame?.isMainFrame ?? false || clicked || ownSite || clickedIn else {
            if Store.testing { windows.linkProbe.handedOff.append("\(scheme): ignored") }
            return
        }
        // An email link, with a webmail chosen (Settings › General): its
        // compose page beside the page, clicked, or once you've said so when
        // the page's script asked (see Webmail.swift).
        if scheme == "mailto", let compose = windows.mail.compose(for: url) {
            let source = tab(for: webView)
            if clicked {
                openCompose(compose, beside: source)
            } else if Store.testing {
                windows.linkProbe.handedOff.append("\(scheme): asked")
            } else {
                let name = windows.mail.webmail.title
                ask(from: webView) { actions in
                    actions.sink { [weak self, weak source] action in
                        guard action == .present, let self else { return }
                        let alert = NSAlert()
                        alert.messageText = "Write an email in \u{201C}\(name)\u{201D}?"
                        alert.informativeText = "\(webView.url?.host() ?? "This page") wants to start an email."
                        alert.addButton(withTitle: "Write")
                        alert.addButton(withTitle: "Cancel")
                        self.pageDialogs.show(alert, over: webView) { answers in
                            answers.sink { [weak self, weak source] answer in
                                guard answer == .alertFirstButtonReturn else { return }
                                self?.openCompose(compose, beside: source)
                            }
                        }
                    }
                }
            }
            return
        }
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            if Store.testing { windows.linkProbe.handedOff.append("\(scheme): no app") }
            return
        }
        // The site and the app, for Always allow (AppSites.swift): a web
        // page's registrable domain, and the app's bundle id. Either missing,
        // the question is asked as before, with no box.
        let page = popupTab(for: webView)
        // Private: the tab's, or a page in a store written nowhere. A private
        // page with no tab to hold the choice is never offered the box.
        let shy = page?.shy == true || !webView.configuration.websiteDataStore.isPersistent
        let site = shy && page == nil ? nil
            : AppSites.site(top: webView.url, frameScheme: source?.securityOrigin.protocol, frameHost: source?.securityOrigin.host)
        let appID = AppSites.id(of: app)
        if appAllowed(appID, site: site, in: page) {
            if Store.testing {
                windows.linkProbe.handedOff.append("\(scheme): allowed")
            } else {
                NSWorkspace.shared.open(url)
            }
            closeLeftover(webView, scheme: scheme)
            return
        }
        // A test run can't show the question (see Dialogs): it says it would.
        if Store.testing {
            windows.linkProbe.handedOff.append("\(scheme): asked")
            return
        }
        if clicked, ["mailto", "tel"].contains(scheme) {
            // Never back to Search, made the Mac's email app with no webmail
            // chosen: the next app that takes email links.
            if scheme == "mailto" { windows.mail.handToSystem(url) } else { NSWorkspace.shared.open(url) }
            return
        }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        // Over its own tab only, as a page's own questions are (see ask).
        ask(from: webView) { actions in
            actions.sink { [weak self] action in
                guard action == .present, let self else { return }
                let alert = NSAlert()
                alert.messageText = "Open \u{201C}\(name)\u{201D}?"
                alert.informativeText = "\(webView.url?.host() ?? "This page") wants to open \(name)."
                alert.addButton(withTitle: "Open")
                alert.addButton(withTitle: "Cancel")
                // The box, only where there is a pair to keep. Unticked each
                // time: a yes for this link is not a yes for every one after.
                let offered = site.flatMap { site in appID.map { (site, $0) } }
                if case let (site, _)? = offered {
                    alert.showsSuppressionButton = true
                    alert.suppressionButton?.title = AppSites.offer(site: site, app: name, shy: shy)
                    alert.suppressionButton?.state = .off
                }
                self.pageDialogs.show(alert, over: webView) { answers in
                    answers.sink { [weak self] answer in
                        guard answer == .alertFirstButtonReturn, let self else { return }
                        if case let (site, appID)? = offered, alert.suppressionButton?.state == .on {
                            self.allowApp(appID, site: site, in: page, shy: shy)
                        }
                        NSWorkspace.shared.open(url)
                        self.closeLeftover(webView, scheme: scheme)
                    }
                }
            }
        }
    }
}
