import AppKit
import Combine
import SearchPluginAPI
import SwiftUI
import WebKit

enum DeveloperPanel: String, CaseIterable, Identifiable {
    case elements = "Elements"
    case console = "Console"
    case network = "Network"
    case sources = "Sources"
    case storage = "Application"
    case performance = "Performance"
    case memory = "Memory"
    case lighthouse = "Lighthouse"
    case recorder = "Recorder"

    var id: Self { self }

    var icon: String {
        switch self {
        case .elements: "chevron.left.forwardslash.chevron.right"
        case .console: "apple.terminal"
        case .network: "point.3.connected.trianglepath.dotted"
        case .sources: "doc.text"
        case .storage: "externaldrive"
        case .performance: "waveform.path"
        case .memory: "memorychip"
        case .lighthouse: "gauge.with.needle"
        case .recorder: "record.circle"
        }
    }
}

/// Built-in and extension pages share the strip, including its overflow.
enum DeveloperToolsTab: Hashable {
    case panel(DeveloperPanel)
    case extensionPanel(String)
}

/// A session's view of the extension panels. Search owns their pages and
/// grants them access to the inspected tab. The package only mounts a view.
@MainActor
final class DeveloperExtensionPanelState: ObservableObject {
    struct Item: Identifiable {
        let id: String
        let title: String
        let icon: NSImage?
    }

    struct Selection {
        let id: String
        let view: NSView?
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var selection: Selection?
    private weak var web: WKWebView?
    private weak var host: SearchDevToolsExtensionHost?
    private var changingSelection = false

    func start(in web: WKWebView, host: SearchDevToolsHost) {
        guard !host.isPrivate(web), let host = host as? SearchDevToolsExtensionHost else { return }
        self.web = web
        self.host = host
        host.startExtensionPanels(in: web) { [weak self, weak web] in
            guard let self, let web, self.web === web else { return }
            self.refresh()
        }
        refresh()
    }

    func stop() {
        let web = self.web
        let host = self.host
        self.web = nil
        self.host = nil
        if !items.isEmpty { items = [] }
        if selection != nil { selection = nil }
        if let web { host?.stopExtensionPanels(in: web) }
    }

    func item(_ id: String) -> Item? { items.first { $0.id == id } }

    func select(_ id: String?) {
        guard let host, let web, !changingSelection else { return }
        if let id, item(id) == nil { return }
        guard id != selection?.id else { return }
        changingSelection = true
        defer { changingSelection = false }
        let view = host.showExtensionPanel(id, in: web)
        let shown = host.selectedExtensionPanel(in: web)
        if let id, shown == id, item(id) != nil {
            selection = Selection(id: id, view: view)
        } else if shown == nil {
            selection = nil
        }
    }

    private func refresh() {
        guard let host, let web else { return }
        items = host.extensionPanels(in: web).compactMap { row in
            guard let id = row["id"], let title = row["title"] else { return nil }
            return Item(id: id, title: title, icon: host.extensionPanelIcon(id, in: web))
        }
        guard !changingSelection else { return }
        if let selected = host.selectedExtensionPanel(in: web), item(selected) != nil {
            select(selected)
        } else if selection != nil {
            selection = nil
        }
    }
}

enum DeveloperDockPosition: String, CaseIterable, Identifiable {
    /// As in Chrome DevTools' Dock side: undocked into a window of its own
    /// first, then left, bottom and right.
    case window, left, bottom, right

    var id: Self { self }
    var vertical: Bool { self == .bottom }
    var title: String { self == .window ? "Undock into separate window" : "Dock to " + rawValue }
    var icon: String {
        switch self {
        case .window: "macwindow.on.rectangle"
        case .left: "rectangle.lefthalf.inset.filled"
        case .bottom: "rectangle.bottomhalf.inset.filled"
        case .right: "rectangle.righthalf.inset.filled"
        }
    }
}

/// Only the dock's connection to its owning plugin. The plugin outlives
/// the dock and already owns the per-tab device and recording sessions.
@MainActor
protocol DeveloperDockOwner: AnyObject {
    var previewFolder: URL? { get }
    var host: SearchDevToolsHost? { get }
    func sharedSession(_ web: WKWebView, making: Bool) -> DevToolsSession?
    func open(_ item: String, webView: WKWebView)
    func removeDock()
}

/// The one inspection session, on one tab at a time, as the package's
/// dock shows it (FullPlugin.dockView).
@MainActor
final class DeveloperInspection {
    weak var session: DeveloperToolsSession?
}

@MainActor
final class DeveloperTools: ObservableObject {
    let inspection = DeveloperInspection()
    private lazy var properties = DeveloperCSSCatalog()
    private lazy var renderer = InspectorRenderer()
    lazy var cookieWrites = DeveloperApplication.CookieWrites()
    lazy var reloads = DeveloperServiceWorkerReloads(defaults: defaults, inspection: inspection)
    lazy var files = DeveloperSourceFiles(defaults: defaults, inspection: inspection, folders: folders)
    private(set) weak var owner: DeveloperDockOwner?
    private let keys = DeveloperToolsKeys()
    private(set) var detached: DeveloperToolsWindow?
    let defaults: UserDefaults
    lazy var shell = DeveloperToolsShell(defaults: defaults)
    lazy var theme = DeveloperToolsThemeStore(defaults: defaults)
    private lazy var formatting = SourceFormattingChoices()

    func sourceFormatting(isPrivate: Bool) -> SourceFormattingChoices {
        isPrivate ? SourceFormattingChoices() : formatting
    }

    private lazy var commandHistory = ConsoleHistory()

    func console(isPrivate: Bool) -> DeveloperConsoleStore {
        DeveloperConsoleStore(defaults: defaults, commands: isPrivate ? nil : commandHistory)
    }

    lazy var shortcuts = DeveloperShortcutStore(defaults: defaults)
    lazy var recorder = DeveloperShortcutRecorder()
    lazy var sheets = DeveloperSheets()

    let clipboard: DeveloperClipboard

    private let folders: any InspectorFolders

    init(defaults: UserDefaults, owner: DeveloperDockOwner?, clipboard: DeveloperClipboard,
         folders: any InspectorFolders) {
        self.folders = folders
        self.clipboard = clipboard
        self.owner = owner
        self.defaults = defaults
        dockPosition = defaults.string(forKey: Self.dockKey).flatMap(DeveloperDockPosition.init) ?? .bottom
    }

    func showWindow(_ content: AnyView, context: DeveloperToolsContext) {
        let window = detached ?? DeveloperToolsWindow(shell: shell, theme: theme)
        detached = window
        window.show(content, context: context)
    }

    private static let dockKey = "developerTools.dock"
    @Published private(set) var session: DeveloperToolsSession? {
        didSet { inspection.session = session }
    }
    @Published var dockPosition: DeveloperDockPosition {
        didSet {
            defaults.set(dockPosition.rawValue, forKey: Self.dockKey)
            owner?.host?.invalidate()
        }
    }
    private var closing: Task<Void, Never>?

    /// The panel's size along the window, kept apart for the bottom and
    /// the sides, as Chrome keeps them.
    func dockSize(vertical: Bool) -> Double {
        let kept = defaults.double(forKey: vertical ? "developerTools.dock.height" : "developerTools.dock.width")
        return kept > 0 ? kept : (vertical ? 338 : 485)
    }

    func setDockSize(_ size: Double, vertical: Bool) {
        defaults.set(max(vertical ? 182 : 270, size), forKey: vertical ? "developerTools.dock.height" : "developerTools.dock.width")
        owner?.host?.invalidate()
    }

    @discardableResult
    func open(web: WKWebView, panel: DeveloperPanel, point: NSPoint? = nil) -> DeveloperToolsSession {
        if session?.web !== web || session?.connectionFailed == true {
            close()
            let isPrivate = owner?.host?.isPrivate(web) ?? true
            let opened = DeveloperToolsSession(web: web, client: owner?.host, defaults: defaults,
                                                   clipboard: clipboard, captures: InspectorCaptures(renderer: renderer),
                                                   shell: shell, files: files, properties: properties,
                                                   cookieWrites: cookieWrites, formatting: sourceFormatting(isPrivate: isPrivate),
                                                   previews: isPrivate ? nil : owner?.previewFolder.map(DeveloperPreviewFiles.init),
                                                   console: console(isPrivate: isPrivate), after: closing)
            session = opened
            keys.install(on: self)
            if let host = owner?.host {
                host.keepAwake(true, webView: web)
                opened.extensionPanels.start(in: web, host: host)
            }
        }
        let session = session!
        session.select(panel)
        if let point { session.inspect(at: point) }
        owner?.host?.invalidate()
        return session
    }

    func close(ifCurrent inspected: DeveloperToolsSession) {
        if session === inspected { close() }
    }

    @discardableResult
    func close() -> Task<Void, Never>? {
        if let session {
            closing = session.disconnect()
            if let web = session.web {
                owner?.host?.keepAwake(false, webView: web)
                owner?.host?.rearm(web)
            }
            self.session = nil
            keys.uninstall()
            owner?.removeDock()
            detached?.dismiss()
            owner?.host?.invalidate()
        }
        return closing
    }

    func isOpen(on web: WKWebView) -> Bool { session?.web === web }

    /// ⌃⇧⌘D: the next side, bottom, right, left.
    func toggleDockSide() {
        dockPosition = switch dockPosition { case .bottom: .right; case .right: .left; default: .bottom }
    }
}
