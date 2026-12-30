import AppKit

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
protocol ApplicationRoutes: LinkRouting, ApplicationLookup {
    func launch(id: String)
}

extension WorkspaceApplications: ApplicationRoutes {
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

    func open(_ url: URL) {
        workspace.open(url)
    }

    func open(_ url: URL, with application: URL) {
        workspace.open([url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    }
}
