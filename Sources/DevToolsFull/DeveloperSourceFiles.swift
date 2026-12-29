import Foundation

/// The same editable files are used by Sources, the command menu and
/// Network. Only opening a feature that reads a folder should scan it.
@MainActor
final class DeveloperSourceFiles {
    private let defaults: UserDefaults
    private let inspection: DeveloperInspection

    lazy var workspace = DeveloperWorkspace(defaults: defaults, inspection: inspection)
    lazy var overrides = DeveloperLocalOverrides(defaults: defaults)
    lazy var snippets = DeveloperSnippets(defaults: defaults)
    lazy var mapQueue = DeveloperSourceMapQueue()

    init(defaults: UserDefaults, inspection: DeveloperInspection) {
        self.defaults = defaults
        self.inspection = inspection
    }
}
