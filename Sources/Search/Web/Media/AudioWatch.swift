import Combine
import WebKit

/// Whether the page is making noise.
///
/// WebKit knows, but only says so through a name that isn't part of the public
/// framework — so it is asked whether it answers to that name at all before
/// anyone listens, and the tab simply goes without the indicator if it doesn't.
@MainActor
final class AudioWatch: NSObject {
    nonisolated private static let key = "_isPlayingAudio"

    private weak var web: WKWebView?
    private let events = PassthroughSubject<Bool, Never>()
    var changes: AnyPublisher<Bool, Never> { events.eraseToAnyPublisher() }

    init?(_ web: WKWebView) {
        guard web.responds(to: NSSelectorFromString(AudioWatch.key)) else { return nil }
        self.web = web
        super.init()
        web.addObserver(self, forKeyPath: AudioWatch.key, options: [.new], context: nil)
    }

    isolated deinit { web?.removeObserver(self, forKeyPath: AudioWatch.key) }

    nonisolated override func observeValue(
        forKeyPath path: String?,
        of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        guard path == AudioWatch.key else { return }
        let on = (change?[.newKey] as? Bool) ?? false
        // A tab may already have replaced its web view by the next turn.
        // Only the registration that observed the change can deliver it.
        DispatchQueue.main.async { [weak self] in self?.events.send(on) }
    }
}
