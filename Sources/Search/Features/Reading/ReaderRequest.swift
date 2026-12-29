import Combine
import MarkdownRendering
import WebKit

protocol ArticleRendering: Sendable {
    func render(_ text: String, base: URL) async -> Markdown.Page
}

/// A renderer only sees the site's copy and its base URL. It has no
/// reference to a tab, browser, credentials or WebKit object.
actor ArticleRenderer: ArticleRendering {
    func render(_ text: String, base: URL) -> Markdown.Page {
        Markdown.page(text, base: base)
    }
}

@MainActor
struct ReaderRequest {
    enum Outcome { case read, unavailable, superseded }

    private weak var view: WKWebView?
    private let page: URL?
    private let renderer: (any ArticleRendering)?

    private let appearance: any ReaderAppearance

    init(view: WKWebView, renderer: (any ArticleRendering)?, appearance: any ReaderAppearance) {
        self.appearance = appearance
        self.view = view
        page = view.url
        self.renderer = renderer
    }

    /// Subscribe on the main actor. Cancelling this subscription invalidates
    /// both the eventual Markdown result and a pending WebKit reply.
    var result: AnyPublisher<Outcome, Never> {
        Deferred {
            let answers = PassthroughSubject<Outcome, Never>()
            let work = Task { @MainActor in
                let outcome = await show()
                guard !Task.isCancelled else { return }
                answers.send(outcome)
                answers.send(completion: .finished)
            }
            return answers.handleEvents(receiveCancel: { work.cancel() })
        }.eraseToAnyPublisher()
    }

    // Same-document navigation can change the URL without committing a load.
    private var current: Bool {
        !Task.isCancelled && view != nil && view?.url == page
    }

    private func show() async -> Outcome {
        guard current else { return .superseded }
        let twin = await article()
        guard current else { return .superseded }

        var arguments: [String: Any] = ["sheet": Reader.sheet, "readerLook": appearance.readerLook.rawValue]
        let answer: Any?
        if let twin {
            arguments["title"] = twin.title
            arguments["html"] = twin.html
            arguments["from"] = twin.from
            answer = try? await view?.callAsyncJavaScript(Reader.show, arguments: arguments, contentWorld: Web.world)
        } else {
            answer = try? await view?.callAsyncJavaScript(Reader.script, arguments: arguments, contentWorld: .page)
        }
        guard current else { return .superseded }
        return answer as? String == "read" ? .read : .unavailable
    }

    private struct Article {
        let title, html, from: String
    }

    private func article() async -> Article? {
        guard let renderer,
              let found = try? await view?.callAsyncJavaScript(Reader.twin, contentWorld: Web.world) as? [String: Any],
              current, let text = found["text"] as? String,
              let address = (found["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let twin = await renderer.render(text, base: address)
        guard !twin.html.isEmpty else { return nil }
        let site = found["from"] as? String ?? ""
        return Article(title: twin.title ?? found["title"] as? String ?? "", html: twin.html,
                       from: site.isEmpty ? "markdown" : "\(site) · markdown")
    }
}
