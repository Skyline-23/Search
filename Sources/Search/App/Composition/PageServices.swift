import Combine
import WebKit

@MainActor
struct PageHandlers {
    let drafts: PageDrafts
    let ambient: YouTubeAmbient
    let mediaKeys: () -> MediaKeysKeeper
}

@MainActor
struct PageDependencies {
    let connections: any PageConnections
    var loading: PageLoading
    var display: PageDisplay
    let capture: WebCaptureEvents
    let handlers: PageHandlers
}

/// A window can lend its tab to another window. The settings, load budget
/// and page registry must follow it, even while it has no window.
@MainActor
final class PageServices {
    weak var windows: Browsers?
    let prefs: Preferences
    var settings: UserDefaults { prefs.store }
    let display: PageDisplay
    let titles: TidyTitles
    let loading: PageLoading
    let connections: any PageConnections
    let passkeys: any PasskeyHandling
    let capture: WebCaptureEvents
    let handlers: PageHandlers
    let directory: ProfileDirectory
    let turns: LoadTurns
    let pace = TabPace()
    let views = NSHashTable<PageView>.weakObjects()
    private var reading: AnyCancellable?

    init(windows: Browsers, prefs: Preferences, directory: ProfileDirectory,
         inputs: PageDependencies, passkeys: any PasskeyHandling) {
        self.windows = windows
        self.directory = directory
        self.prefs = prefs
        self.passkeys = passkeys
        display = inputs.display
        titles = TidyTitles(windows: windows, preferences: prefs,
                            model: inputs.display.titleModel, delay: inputs.display.titleDelay)
        loading = inputs.loading
        connections = inputs.connections
        capture = inputs.capture
        handlers = inputs.handlers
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
        display.icons.forgetShy()
    }

    /// Views created independently of a window, including WebKit helpers.
    static var live: PageServices { Shared.windows.pageServices }
}

extension Tab {
    convenience init(shy: Bool = false, bench: Bool = false, configuration: WKWebViewConfiguration? = nil) {
        self.init(services: .live, shy: shy, bench: bench, configuration: configuration)
    }

    convenience init(space: UUID) { self.init(services: .live, space: space) }
    convenience init(drawing: Void) { self.init(services: .live, drawing: drawing) }
}
