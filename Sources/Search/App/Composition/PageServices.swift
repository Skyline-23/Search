import Combine
import WebKit

/// A window can lend its tab to another window. The settings, load budget
/// and page registry must follow it, even while it has no window.
@MainActor
final class PageServices {
    weak var windows: Browsers?
    let prefs: Preferences
    var settings: UserDefaults { prefs.store }
    let web: WebServices
    let directory: ProfileDirectory
    let turns: LoadTurns
    let pace = TabPace()
    let views = NSHashTable<PageView>.weakObjects()
    private var reading: AnyCancellable?

    init(windows: Browsers, prefs: Preferences, web: WebServices) {
        self.windows = windows
        directory = windows.application.directory
        self.prefs = prefs
        self.web = web
        turns = LoadTurns(settings: prefs.store)
    }

    func followReadingChanges() {
        guard reading == nil else { return }
        reading = prefs.$showsReading.removeDuplicates().dropFirst().sink { [weak self] on in
            let source = ScrollRelay.setReading(on)
            for page in self?.views.allObjects ?? [] { page.evaluateInSearch(source) }
        }
    }

    func forgetPrivateIcons(after tab: Tab) {
        for window in windows?.all ?? [] {
            if window.tabs.contains(where: { $0 !== tab && $0.shy }) ||
                window.parkedTabs.contains(where: { $0 !== tab && $0.shy }) { return }
        }
        web.icons.forgetShy()
    }

    /// Views created independently of a window, including WebKit helpers.
    static var live: PageServices { Shared.windows.pageServices }
}

extension Browser {
    var pageServices: PageServices { windows.pageServices }
}

extension Tab {
    convenience init(shy: Bool = false, bench: Bool = false, configuration: WKWebViewConfiguration? = nil) {
        self.init(services: .live, shy: shy, bench: bench, configuration: configuration)
    }

    convenience init(space: UUID) { self.init(services: .live, space: space) }
    convenience init(drawing: Void) { self.init(services: .live, drawing: drawing) }
}
