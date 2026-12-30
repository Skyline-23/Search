import Foundation

/// A single revision of the file list and its reverse index.
struct WorkspaceIndex: Sendable {
    let files: [String]
    let byName: [String: [String]]
}

struct WorkspaceScan: Sendable {
    let folder: URL
    let pattern: String
    let excluding: [String]
}

protocol WorkspaceIndexing: Sendable {
    func read(_ request: WorkspaceScan) async -> WorkspaceIndex
}

/// Bound folder traversal to one scan at a time in each inspector. A new
/// request can revoke a previous one even if a directory read is in flight.
actor WorkspaceReader: WorkspaceIndexing {
    func read(_ request: WorkspaceScan) -> WorkspaceIndex {
        if Task.isCancelled { return WorkspaceIndex(files: [], byName: [:]) }
        var found: [String] = []
        var names: [String: [String]] = [:]
        let root = request.folder.standardizedFileURL.path
        let expression = DeveloperWorkspace.excludeExpression(request.pattern)
        if let walker = FileManager.default.enumerator(at: request.folder, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                                       options: [.skipsPackageDescendants]) {
            for case let url as URL in walker {
                if Task.isCancelled { break }
                guard found.count < DeveloperWorkspace.fileLimit else { break }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                let name = url.lastPathComponent
                let full = url.standardizedFileURL.path
                let relative = full.hasPrefix(root + "/") ? String(full.dropFirst(root.count + 1)) : name
                let isFolder = values?.isDirectory == true
                if name.hasPrefix(".") || DeveloperWorkspace.matchesExcludePattern(relative, isFolder: isFolder, expression: expression)
                    || (isFolder && DeveloperWorkspace.isExcluded(relative, by: request.excluding)) {
                    if isFolder { walker.skipDescendants() }
                    continue
                }
                guard values?.isRegularFile == true else { continue }
                guard full.hasPrefix(root + "/") else { continue }
                found.append(relative)
                names[name, default: []].append(relative)
            }
        }
        return WorkspaceIndex(files: found, byName: names)
    }
}
