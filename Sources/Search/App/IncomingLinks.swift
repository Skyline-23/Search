import Combine
import AppKit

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

/// Opening a link in the background must return focus to its sender. Each
/// application keeps its own launch and activation history.
@MainActor
final class LinkActivation {
    private(set) var launched = false
    private(set) var shownAt: Date?
    private(set) var activatedAt: Date?
    private var watching = Set<AnyCancellable>()

    func didLaunch() { launched = true }

    /// macOS shows a hidden app (⌘H), and brings it in front, about 40 ms
    /// before it hands it a link: by the time the link comes the app is
    /// neither hidden nor behind, so when it last was is kept here.
    func watch(_ app: NSApplication, center: NotificationCenter = .default) {
        watching.removeAll()
        center.publisher(for: NSApplication.didUnhideNotification, object: app)
            .sink { [weak self] _ in self?.shownAt = Date() }
            .store(in: &watching)
        center.publisher(for: NSApplication.didBecomeActiveNotification, object: app)
            .sink { [weak self] _ in self?.activatedAt = Date() }
            .store(in: &watching)
    }

    static func cameWhile(_ now: Bool, endedAgo seconds: TimeInterval?) -> Bool {
        now || (seconds ?? .infinity) < 1
    }

    /// A link that came while the app was hidden (⌘H).
    var cameWhileHidden: Bool {
        Self.cameWhile(NSApp.isHidden, endedAgo: since(shownAt))
    }

    /// A link that brought the app in front: one that launched it, or came
    /// while another app was in front.
    var broughtForward: Bool {
        !launched || Self.cameWhile(!NSApp.isActive, endedAgo: since(activatedAt))
    }

    private func since(_ date: Date?) -> TimeInterval? {
        date.map { Date().timeIntervalSince($0) }
    }

    /// Files and anything else the system opens with the app: an address, or
    /// a page on this Mac — an .html or .xhtml double-clicked in the Finder
    /// once Search is the Mac's browser (it says it can open them, see
    /// build.sh), which this used to drop without a word.
}
