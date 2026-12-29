import Combine
import Foundation

/// Synthetic navigation probes can observe only the application running
/// the probe. An item in a menu doesn't need to retain a browser.
@MainActor
final class LinkProbe {
    var handedOff: [String] = []
    var mail: [String] = []
}

/// Addresses can arrive before the first scene. Queue these in order
/// and install one receiver, even when multiple windows arrive together.
@MainActor
final class IncomingLinks {
    private var pending: [URL] = []
    private let arrivals = PassthroughSubject<URL, Never>()
    private var delivery: AnyCancellable?

    private var requested = false
    var needsWindow: Bool { delivery == nil }

    func requestFirstScene() -> Bool {
        guard needsWindow, !requested else { return false }
        requested = true
        return true
    }

    func receive(_ url: URL) -> Bool {
        guard delivery != nil else {
            pending.append(url)
            return false
        }
        arrivals.send(url)
        return true
    }

    func start(in windows: Browsers) -> [URL] {
        guard delivery == nil else { return [] }
        delivery = arrivals.sink { [weak windows] url in
            guard let windows else { return }
            Links.land(url, in: windows)
            Links.comeForward()
        }
        defer { pending = [] }
        return pending
    }
}
