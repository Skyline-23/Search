import AutofillRules
import Combine
import MediaKeyRouting
import WebKit

@MainActor
struct PageHandlers {
    let drafts: PageDrafts
    let ambient: YouTubeAmbient
    let mediaKeys: MediaKeysKeeper
    let dialogs: PageDialogs
    /// Only test compositions accept local stand-ins for payment frames.
    var paymentFrames: TestPaymentFrames?

    /// Take a fresh snapshot on each decision. Only the probe composition
    /// injects a frame list, even when the list is empty.
    var cardGate: CardGate {
        guard let paymentFrames else { return CardGate() }
        return CardGate(testOrigins: paymentFrames.origins)
    }
}

@MainActor
final class TestPaymentFrames {
    var origins: Set<String> = []
}

/// Escape and pointer capture can cross windows, but cannot cross launches.
@MainActor
final class PageInput {
    let events: NotificationCenter
    private let physical: Bool
    /// Keys already used by the page which WebKit reported as unused.
    var quieted = 0
    private(set) lazy var pointer = PointerLock(physical: physical, motion: motion)
    private(set) lazy var escape = FullScreenEscape(present: physical, motion: motion, events: events)

    private let motion: Motion

    init(physical: Bool, motion: Motion, events: NotificationCenter) {
        self.events = events
        self.physical = physical
        self.motion = motion
    }
}

@MainActor
struct PageDependencies {
    let input: PageInput
    let processes: PageProcesses
    var pictures: any SleepingPictureStorage
    var retries: PageRetries
    let learnedSites: LearnedSites
    let clipboard: any ClipboardSource
    let connections: any PageConnections
    let extensionStorage: any ExtensionStorage
    let extensionDevices: any ExtensionDevices
    var memory: PageMemoryInput
    let sessions: WebsiteSessions
    var loading: PageLoading
    var display: PageDisplay
    let panels: SidePanelPages
    let observeCapture: Bool
    let translation: PageTranslator.Engine
    let handlers: PageHandlers
}

/// A window can lend its tab to another window. The settings, load budget
/// and page registry must follow it, even while it has no window.
@MainActor
final class PageServices {
    weak var windows: Browsers?
    let input: PageInput
    let processes: PageProcesses
    let pictures: any SleepingPictureStorage
    let retries: PageRetries
    let prefs: Preferences
    let swipe: SwipeSettings
    let midi: WebMIDI
    var settings: UserDefaults { prefs.store }
    let display: PageDisplay
    private(set) lazy var inspectorStyle = InspectorStyle(options: prefs)
    let labels = AtRest.Labels()
    private(set) lazy var contrast = IncreasedContrast(changes: display.contrast)
    let titles: TidyTitles
    let sessions: WebsiteSessions
    let learnedSites: LearnedSites
    let proxy: BrowserProxy
    let loading: PageLoading
    let clipboard: any ClipboardSource
    let connections: any PageConnections
    let extensions: ExtensionDirectory
    let passkeys: any PasskeyHandling
    let destinations: BrowserMenuSource
    let panels: SidePanelPages
    let capture = WebCaptureEvents()
    let translation: PageTranslator.Engine
    let handlers: PageHandlers
    let directory: ProfileDirectory
    let configuration: PageConfiguration
    let turns: LoadTurns
    let memory: PageMemory
    private(set) lazy var surface = PageSurface(
        windows: windows, extensions: extensions, prefs: prefs,
        menus: PageMenuInputs(prefs: prefs, clipboard: clipboard, inspection: loading.packages),
        connections: connections, input: input, swipe: swipe, midi: midi, turns: turns, retries: retries,
        views: views, styles: display.styles, youtubeHosts: loading.shield.sites.youtubeHosts
    )

    let pace = TabPace()
    let meetPanels = MeetPanels()
    /// A swipe can show another profile without opening either cookie
    /// store. Only tabs drawn for this application share the empty store.
    private(set) lazy var drawingStore = WKWebsiteDataStore.nonPersistent()

    /// The bench's alive count must include closed tabs held by a leak.
    /// A production launch never allocates this weak table.
    private(set) lazy var liveTabs = NSHashTable<Tab>.weakObjects()
    let views = NSHashTable<PageView>.weakObjects()
    private(set) lazy var frameRate = FrameRate(views: views, panels: panels, preferences: prefs, power: display.power)
    private var switches: Set<AnyCancellable> = []
    private var erasure: AnyCancellable?
    private var reading: AnyCancellable?

    init(windows: Browsers, prefs: Preferences, directory: ProfileDirectory,
         inputs: PageDependencies, passkeys: any PasskeyHandling, destinations: BrowserMenuSource) {
        self.destinations = destinations
        self.windows = windows
        input = inputs.input
        processes = inputs.processes
        pictures = inputs.pictures
        retries = inputs.retries
        self.directory = directory
        self.prefs = prefs
        swipe = SwipeSettings(prefs)
        midi = WebMIDI(permission: prefs.$webMIDI.eraseToAnyPublisher())
        self.passkeys = passkeys
        display = inputs.display
        titles = TidyTitles(windows: windows, preferences: prefs,
                            model: inputs.display.titleModel, delay: inputs.display.titleDelay)
        sessions = inputs.sessions
        learnedSites = inputs.learnedSites
        proxy = inputs.extensionStorage.proxy
        loading = inputs.loading
        loading.packages.windows = windows
        clipboard = inputs.clipboard
        connections = inputs.connections
        extensions = ExtensionDirectory(windows: windows, profiles: directory, storage: inputs.extensionStorage,
                                        devices: inputs.extensionDevices, processes: processes, motion: prefs.motion)
        configuration = PageConfiguration(directory: directory, prefs: prefs, connections: inputs.connections,
                                          processes: processes, extensions: extensions)
        display.icons.extensionIcons = extensions
        panels = inputs.panels
        if inputs.observeCapture { capture.observe(extensions) }
        translation = inputs.translation
        handlers = inputs.handlers
        turns = LoadTurns(settings: prefs.store)
        memory = PageMemory(windows: windows, prefs: prefs, views: views, input: inputs.memory)
        display.styles.follow(prefs).store(in: &switches)
        directory.libraries.removedPages
            .sink { [weak icons = display.icons] url in icons?.forget(url) }
            .store(in: &switches)
        prefs.$userScripts.removeDuplicates()
            .assign(to: \.on, on: display.scripts)
            .store(in: &switches)
        // A switch reaches the pages already in this app, without reloading.
        prefs.$floatStyle.combineLatest(prefs.$floatsScrolled)
            .map { NativePiP.allowed($0, whenScrolled: $1) }
            .removeDuplicates().dropFirst()
            .sink { [weak views] allowed in
                for page in views?.allObjects ?? [] {
                    NativePiP.allow(page.configuration.preferences, on: allowed)
                }
            }.store(in: &switches)
        prefs.$fullScreenInWindow.removeDuplicates().dropFirst().sink { [weak views] enabled in
            for page in views?.allObjects ?? [] { InWindowFullScreen.update(page, enabled: enabled) }
        }.store(in: &switches)
        prefs.$removesClickIDs.removeDuplicates().dropFirst().sink { [weak views] enabled in
            for page in views?.allObjects ?? [] {
                ClickIDs.apply(to: page.configuration.preferences, on: enabled,
                               shy: !page.configuration.websiteDataStore.isPersistent)
            }
        }.store(in: &switches)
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
        directory.websites.willClear
            .compactMap(\.store)
            .sink { [weak windows] store in windows?.all.first?.forgetDownloads(of: store) }
            .store(in: &switches)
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
}
