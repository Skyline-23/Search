import Combine
import WebKit

/// The stage and sidebar rows stay in place until the handoff settles.
/// Requests can overlap for one tab. Each one releases only its own holds.
@MainActor
final class VideoHandoff {
    private weak var owner: Browser?
    private weak var source: Tab?
    private weak var stage: StageView?
    private let document: UInt64
    private let held: [Tab.ID]
    private let spaceRequest: UUID?
    private var completed = false
    let page: PageView

    init(in browser: Browser, from tab: Tab, quietly: Bool, otherwise: Tab?, spaceRequest: UUID?) {
        owner = browser
        source = tab
        page = tab.web
        document = tab.documentGeneration
        self.spaceRequest = spaceRequest
        stage = page.superview as? StageView
        held = quietly ? browser.holdPlayers(for: tab, otherwise: otherwise) : []
        stage?.keep(page)
    }

    // A completed subscription can send cancellation while tearing down.
    // The floating window owns an accepted video by then.
    var pendingOnPage: Bool {
        !completed && source?.built === page && source?.documentGeneration == document
    }

    var current: Tab? {
        guard pendingOnPage, let owner, !owner.retired, source?.delegate === owner else { return nil }
        return source
    }

    func finish() {
        guard !completed else { return }
        completed = true
        owner?.releasePlayers(held)
        stage?.letGo(page)
    }

    func cancel() {
        guard !completed else { return }
        finish()
        if let spaceRequest { _ = owner?.spaceFloat.finish(spaceRequest) }
    }
}
