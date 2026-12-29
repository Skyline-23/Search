import WebKit

@MainActor
protocol PageFinding: AnyObject {
    func update(on web: WKWebView, query: String, matchCase: Bool, wholeWords: Bool,
                centers: Bool, steps: Int, generation: UInt64) async -> PageFind.Result
    func clear(on web: WKWebView, generation: UInt64) async -> PageFind.Result
}

extension PageFind: PageFinding {}

/// The find bar observes its own state. A match count should never
/// invalidate a window full of tabs or keep a discarded page alive.
@MainActor
final class FindSession {
    let state = FindState()
    let indicator = FindIndicator()
    let page: any PageFinding
    var requests = FindRequests()
    var resetting = false
    weak var web: WKWebView?

    init(page: any PageFinding) { self.page = page }

    func forget() {
        indicator.dismiss()
        requests.reset()
        web = nil
    }

    func clear(_ web: WKWebView) {
        let generation = requests.generation
        Task { [page] in _ = await page.clear(on: web, generation: generation) }
    }
}
