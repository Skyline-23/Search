import Foundation

/// The same editable files are used by Sources, the command menu and
/// Network. Only opening a feature that reads a folder should scan it.
@MainActor
final class DeveloperSourceFiles {
    private let defaults: UserDefaults
    private let inspection: DeveloperInspection
    private let folders: any InspectorFolders

    lazy var workspace = DeveloperWorkspace(defaults: defaults, inspection: inspection,
                                            picker: folders, reader: WorkspaceReader())
    lazy var overrides = DeveloperLocalOverrides(defaults: defaults, picker: folders,
                                                reader: OverrideReader(), compiler: OverrideCompiler())
    lazy var snippets = DeveloperSnippets(defaults: defaults)
    lazy var mapQueue = DeveloperSourceMapQueue()

    init(defaults: UserDefaults, inspection: DeveloperInspection, folders: any InspectorFolders) {
        self.folders = folders
        self.defaults = defaults
        self.inspection = inspection
    }
}
