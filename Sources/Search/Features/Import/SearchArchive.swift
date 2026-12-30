import Foundation

/// Bring Things Over checks settings first, then spaces, before passing
/// unrelated JSON to the regular importers. Direct pickers accept one type.
enum SearchArchive: Sendable {
    enum Selection: Sendable { case automatic, settings, spaces }

    struct Request: Sendable {
        let file: URL
        let selection: Selection
    }

    case settings(SettingsTransfer.Review)
    case spaces(ArcSidebar)
}

struct SearchArchiveReader: ImportReading {
    func read(_ request: SearchArchive.Request, control: ImportFile.Control) throws -> SearchArchive? {
        let file = request.file
        guard file.pathExtension.lowercased() == "json" else { return nil }
        try control.checkCancellation()
        if request.selection != .spaces, let settings = try SettingsTransfer.read(file) {
            try control.checkCancellation()
            return .settings(.init(settings))
        }
        try control.checkCancellation()
        guard request.selection != .settings,
              let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= SpacesExport.limit,
              let data = try? Data(contentsOf: file), data.count <= SpacesExport.limit else { return nil }
        try control.checkCancellation()
        guard let bundle = SpacesExport.bundle(data) else { return nil }
        try control.checkCancellation()
        return .spaces(SpacesExport.sidebar(bundle))
    }
}
