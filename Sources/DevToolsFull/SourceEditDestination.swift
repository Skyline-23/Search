import Foundation

/// An editor can outlive a workspace mapping. A missed lookup on refresh
/// must never turn a save into a write to a different folder.
enum SourceEditDestination: Equatable {
    case workspace(DeveloperWorkspace.Mapping)
    case overrides(URL)

    @MainActor
    static func resolve(_ url: String, page: String?, in files: DeveloperSourceFiles) -> Self? {
        if let folder = files.overrides.folder, files.overrides.isOverridden(url) {
            return .overrides(folder)
        }
        return files.workspace.mapping(for: url, page: page).map(Self.workspace)
    }

    @MainActor
    func save(_ text: String, url: String, css: Bool, page: String?, files: DeveloperSourceFiles) throws {
        guard Self.resolve(url, page: page, in: files) == self else {
            throw DeveloperLocalOverrides.OverrideError("The original file is no longer mapped. Your edits are still open.")
        }
        switch self {
        case .workspace:
            try files.workspace.save(url: url, page: page, content: text, needsReload: !css)
        case .overrides:
            try files.overrides.save(url: url, content: text)
        }
    }
}
