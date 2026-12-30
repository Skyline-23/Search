import AppKit
import Combine
import UniformTypeIdentifiers

/// Window activation and workspace events come from different channels.
/// Tests provide both per application without watching the current desktop.
@MainActor
protocol DesktopActivity {
    var appEvents: NotificationCenter { get }
    var isActive: Bool { get }
    var workspaceEvents: NotificationCenter { get }
    var frontmost: NSRunningApplication? { get }
}

extension DesktopActivity {
    var closingWindows: AnyPublisher<NSWindow, Never> {
        appEvents.publisher(for: NSWindow.willCloseNotification)
            .compactMap { $0.object as? NSWindow }
            .eraseToAnyPublisher()
    }
}

extension WorkspaceApplications: DesktopActivity {
    var appEvents: NotificationCenter { .default }
    var isActive: Bool { NSApp.isActive }
    var workspaceEvents: NotificationCenter { workspace.notificationCenter }
    var frontmost: NSRunningApplication? { workspace.frontmostApplication }
}

/// Opening a URL doesn't give a view access to the installed-app list.
@MainActor
protocol LinkOpening {
    func open(_ url: URL)
}

@MainActor
protocol LinkRouting: LinkOpening {
    func handler(for url: URL) -> URL?
    func handlers(for url: URL) -> [URL]
    func open(_ url: URL, with application: URL)
}

@MainActor
protocol ApplicationLookup {
    func application(id: String) -> URL?
}

@MainActor
protocol BrowserDestinations {
    func installedBrowsers() -> [OtherBrowsers.App]
    func open(_ url: URL, with application: URL)
}

@MainActor
protocol FileIcons {
    func icon(for file: URL) -> NSImage
    func icon(for type: UTType) -> NSImage
}

@MainActor
protocol FilePresentation: FileIcons, LinkOpening {
    func reveal(_ file: URL)
}

@MainActor
protocol ApplicationRoutes: LinkRouting, ApplicationLookup, BrowserDestinations, FilePresentation {
    func launch(id: String)
}

extension WorkspaceApplications: ApplicationRoutes {
    /// Ask about a generic address. Never send the selected page to
    /// unrelated applications when populating a menu.
    func installedBrowsers() -> [OtherBrowsers.App] {
        let probe = URL(string: "https://example.com")!
        return handlers(for: probe).compactMap { path in
            guard let id = Bundle(url: path)?.bundleIdentifier else { return nil }
            let name = FileManager.default.displayName(atPath: path.path).replacingOccurrences(of: ".app", with: "")
            return OtherBrowsers.App(id: id, name: name, path: path)
        }
    }

    func handler(for url: URL) -> URL? {
        workspace.urlForApplication(toOpen: url)
    }

    func handlers(for url: URL) -> [URL] {
        workspace.urlsForApplications(toOpen: url)
    }

    func application(id: String) -> URL? {
        workspace.urlForApplication(withBundleIdentifier: id)
    }

    func launch(id: String) {
        guard let app = application(id: id) else { return }
        workspace.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func reveal(_ file: URL) {
        workspace.activateFileViewerSelecting([file])
    }

    func icon(for file: URL) -> NSImage {
        workspace.icon(forFile: file.path)
    }

    func icon(for type: UTType) -> NSImage {
        workspace.icon(for: type)
    }

    func open(_ url: URL) {
        workspace.open(url)
    }

    func open(_ url: URL, with application: URL) {
        workspace.open([url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    }
}
