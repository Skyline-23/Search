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
    let extensionStorage: any ExtensionStorage
    var memory: PageMemoryInput
    var loading: PageLoading
    var display: PageDisplay
    let panels: SidePanelPages
    let capture: WebCaptureEvents
    let translation: PageTranslator.Engine
    let handlers: PageHandlers
}

/// A window can lend its tab to another window. The settings, load budget
/// and page registry must follow it, even while it has no window.
@MainActor
final class PageServices {
    weak var windows: Browsers?
    let prefs: Preferences
    let swipe: SwipeSettings
    var settings: UserDefaults { prefs.store }
    let display: PageDisplay
    let titles: TidyTitles
    let loading: PageLoading
    let connections: any PageConnections
    let extensions: ExtensionDirectory
    let passkeys: any PasskeyHandling
    let panels: SidePanelPages
    let capture: WebCaptureEvents
    let translation: PageTranslator.Engine
    let handlers: PageHandlers
    let directory: ProfileDirectory
    let turns: LoadTurns
    let memory: PageMemory
    let pace = TabPace()
    let meetPanels = MeetPanels()
    let views = NSHashTable<PageView>.weakObjects()
    private(set) lazy var frameRate = FrameRate(views: views, panels: panels, preferences: prefs, power: display.power)
    private var switches: Set<AnyCancellable> = []
    private var erasure: AnyCancellable?
    private var reading: AnyCancellable?

    init(windows: Browsers, prefs: Preferences, directory: ProfileDirectory,
         inputs: PageDependencies, passkeys: any PasskeyHandling) {
        self.windows = windows
        self.directory = directory
        self.prefs = prefs
        swipe = SwipeSettings(prefs)
        self.passkeys = passkeys
        display = inputs.display
        titles = TidyTitles(windows: windows, preferences: prefs,
                            model: inputs.display.titleModel, delay: inputs.display.titleDelay)
        loading = inputs.loading
        connections = inputs.connections
        extensions = ExtensionDirectory(windows: windows, profiles: directory, storage: inputs.extensionStorage,
                                        separate: prefs.profileExtensions)
        panels = inputs.panels
        capture = inputs.capture
        translation = inputs.translation
        handlers = inputs.handlers
        turns = LoadTurns(settings: prefs.store)
        memory = PageMemory(windows: windows, prefs: prefs, views: views, input: inputs.memory)
        display.styles.follow(prefs).store(in: &switches)
        prefs.$userScripts.removeDuplicates()
            .assign(to: \.on, on: display.scripts)
            .store(in: &switches)
        // A switch reaches the pages already in this app, without reloading.
        prefs.$tabHighlightsLinks.dropFirst().sink { [weak views] enabled in
            for page in views?.allObjects ?? [] {
                page.configuration.preferences.tabFocusesLinks = enabled
            }
        }.store(in: &switches)
        prefs.$backspaceGoesBack.dropFirst().sink { [weak views] enabled in
            for page in views?.allObjects ?? [] {
                Web.backspace(page.configuration.preferences, goesBack: enabled)
            }
        }.store(in: &switches)
        // A parked site can still write to a store after the window closes.
        // Release it before deleting a space, including a remote deletion.
        erasure = directory.websites.willErase.sink { [weak panels] in panels?.forgetKept() }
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
