import AppKit
import Combine

@MainActor
protocol InspectorWorkspace {
    func activateFileViewerSelecting(_ urls: [URL])
}

extension NSWorkspace: InspectorWorkspace {}

/// A source menu can reveal one file. It never receives the rest of
/// the workspace or the inspector session.
@MainActor
final class InspectorFinder: ObservableObject {
    private let workspace: any InspectorWorkspace

    init(workspace: any InspectorWorkspace) {
        self.workspace = workspace
    }

    convenience init() {
        self.init(workspace: NSWorkspace.shared)
    }

    func reveal(_ url: URL) {
        workspace.activateFileViewerSelecting([url])
    }
}
