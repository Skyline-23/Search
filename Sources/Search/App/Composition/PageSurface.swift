import Combine
import WebKit

/// A web view can start networking and report interaction. Store setup,
/// proxy selection and notification registration remain with the tab.
@MainActor
protocol PageInteraction: NetworkStartup {
    func interacted(with page: WKWebView)
}

@MainActor
protocol PageSurfaceSettings: AnyObject {
    var motion: Motion { get }
    var singleKeyNavigation: Bool { get }
    var wheelZoom: Bool { get }
    var wheelGlides: Bool { get }
    var fullScreenInWindow: Bool { get }
    var keepsWindow: Bool { get }
    var floatYouTubeSkipAd: Bool { get }
}

@MainActor
protocol PageMenuSettings: AnyObject {
    var splitView: Bool { get }
    var bookmarksFromMenu: Bool { get }
    var goToSelection: Bool { get }
    var offersOtherBrowsers: Bool { get }
    var translateTarget: String { get }
}

extension Preferences: PageSurfaceSettings, PageMenuSettings {}

@MainActor
protocol PageInspection {
    func inspect(at point: NSPoint, in web: WKWebView, browser: Browser) -> Bool
    func inspectorReady(_ web: WKWebView) -> AnyPublisher<Void, Never>
}

extension DevToolsPackages: PageInspection {}

@MainActor
struct PageMenuInputs {
    let prefs: any PageMenuSettings
    let clipboard: any ClipboardSource
    let inspection: any PageInspection
}

/// Shared only by views belonging to one application. A view can move to
/// another window without retaining its tab's profile or credential services.
@MainActor
final class PageSurface {
    private weak var windows: Browsers?
    private weak var extensions: ExtensionDirectory?
    let prefs: any PageSurfaceSettings
    let menus: PageMenuInputs
    let connections: any PageInteraction
    let input: PageInput
    let swipe: SwipeSettings
    let midi: WebMIDI
    let turns: LoadTurns
    let retries: PageRetries
    let views: NSHashTable<PageView>
    let styles: SiteStyles
    let youtubeHosts: [String]
    private(set) lazy var presentation = InWindowFullScreen(events: input.events)

    /// The size the last page seen in a window was given, which a tab's new
    /// page starts at (Tab.build, #2488) until its stage sizes it.
    var lastPageSize = NSSize(width: 1200, height: 800)

    init(windows: Browsers?, extensions: ExtensionDirectory, prefs: any PageSurfaceSettings, menus: PageMenuInputs,
         connections: any PageInteraction, input: PageInput, swipe: SwipeSettings, midi: WebMIDI, turns: LoadTurns,
         retries: PageRetries, views: NSHashTable<PageView>, styles: SiteStyles, youtubeHosts: [String]) {
        self.windows = windows
        self.extensions = extensions
        self.prefs = prefs
        self.menus = menus
        self.connections = connections
        self.input = input
        self.swipe = swipe
        self.midi = midi
        self.turns = turns
        self.retries = retries
        self.views = views
        self.styles = styles
        self.youtubeHosts = youtubeHosts
    }

    func browser(for window: NSWindow?) -> Browser? { windows?.browser(for: window) }

    func owner(of web: WKWebView) -> Tab? {
        windows?.all.lazy.flatMap(\.tabs).first { $0.built === web }
    }

    func followTitle(of web: WKWebView) {
        FullScreenTitle.follow(web, in: windows)
    }

    @available(macOS 15.4, *)
    func belongsToExtension(_ web: WKWebView) -> Bool {
        extensions?.ownsPages(web.configuration.userContentController) == true
    }
}

extension PageSurface: StageFullScreenHost {
    var keepsWindow: Bool { prefs.keepsWindow }

    /// A closed page no longer owns a placeholder. Check only tabs
    /// still in this application, including those in another Space.
    var anyPageAway: Bool {
        windows?.all.contains {
            $0.tabs.contains { tab in
                guard let web = tab.built else { return false }
                return !web.usesInWindowFullScreen && web.fullscreenState != .notInFullscreen
            }
        } ?? false
    }

    func revealChrome(for web: WKWebView) {
        owner(of: web)?.immersed = false
    }

    func returnToVideo(_ web: WKWebView) { web.window?.makeKeyAndOrderFront(nil) }

    func endFullScreen(_ web: WKWebView) {
        web.evaluateInSearch("if (document.fullscreenElement) document.exitFullscreen(); void 0")
    }
}
