import WebKit

extension Browser {
    /// Anything the window can't show is something to keep instead.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if response.isForMainFrame {
            pageServices.loading.packages.heard(response.response, for: webView)
            if let tab = anyTab(for: webView) {
                tab.remoteMarkdownResponse = nil
                if prefs.localMarkdown, !tab.agent, let http = response.response as? HTTPURLResponse,
                   RemoteMarkdown.accepts(http) {
                    tab.remoteMarkdownResponse = http
                }
            }
        }
        // An answer with nothing in it and no type, which nobody asked to
        // keep, is no file (EmptyAnswer). The tab's own page is asked for
        // again, which brings it when WebKit was the one that lost it; only
        // once, so one that keeps answering like this is stopped, and says
        // so, rather than loaded for ever.
        switch EmptyAnswer.verdict(response.response, mainFrame: response.isForMainFrame, showable: response.canShowMIMEType) {
        case .keep:
            break
        case .ignore:
            decisionHandler(.cancel)
            return
        case .askAgain:
            decisionHandler(.cancel)
            let id = ObjectIdentifier(webView)
            guard let url = response.response.url ?? webView.url else { return }
            let tab = tab(for: webView) ?? littleTab(for: webView) ?? peekPage(of: webView)
            // What a form sent is never sent again, nor asked for without it.
            if transfers.emptyAnswerRetried[id] != url, tab?.dnsRetry.askedByForm(url) != true {
                transfers.emptyAnswerRetried[id] = url
                webView.load(URLRequest(url: url))
            } else {
                tab?.failed(at: url)
                tab?.failure = EmptyAnswer.nothing
            }
            return
        }
        // A redirect (3xx) has nowhere to be shown and carries no content of
        // its own, but must be followed rather than downloaded — even if its
        // headers say `application/binary` or `application/octet-stream`, as
        // youtube.com and some servers do on their redirects.
        if let http = response.response as? HTTPURLResponse, (300...399).contains(http.statusCode) {
            decisionHandler(.allow)
            return
        }
        // A server that says "attachment" means a file to keep, even one
        // WebKit could show. Gmail's download button loads the attachment
        // into a hidden frame and counts on exactly that: a PDF shown there
        // instead was the button doing nothing at all.
        if let http = response.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment") {
            decisionHandler(.download)
            return
        }
        // Navigation inside a page: wait for WebKit to grant the file load.
        // A URL merely requested by a frame isn't permission to read a file.
        if response.isForMainFrame, let url = response.response.url, url.isFileURL,
           let tab = tab(for: webView), tab.canOpenMarkdown(url) {
            decisionHandler(.cancel)
            tab.go(to: url)
            return
        }
        // A text file already on this Mac that WebKit has no type for — a
        // hosts file, a .yaml, a Dockerfile — is shown as text, as in Safari
        // and Chrome, rather than copied into Downloads (#525). And one it
        // does show as text is read as UTF-8: WebKit took a file's text for
        // Windows-1252, and every accent in it came out as two letters.
        // Read off the main thread, a file on a slow share included; the
        // decision waits for it, and the window doesn't.
        let plain = response.response.mimeType?.lowercased() == "text/plain"
        if !response.canShowMIMEType || plain, response.isForMainFrame,
           let url = response.response.url, url.isFileURL {
            let showable = response.canShowMIMEType
            Task.detached(priority: .userInitiated) {
                let text = LocalText.contents(of: url)
                await MainActor.run {
                    guard let text else {
                        decisionHandler(showable ? .allow : .download)
                        return
                    }
                    decisionHandler(.cancel)
                    webView.load(text, mimeType: "text/plain", characterEncodingName: "utf-8", baseURL: url)
                }
            }
            return
        }
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }
}
