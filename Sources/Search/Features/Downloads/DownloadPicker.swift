import AppKit

/// The preflight and the save panel belong to the same application as
/// the active transfers. The folder can still refuse WebKit after a
/// successful preflight (Files and Folders privacy, idea 1324).
@MainActor
protocol DownloadPicking {
    func canWrite(in folder: URL) -> Bool
    func pick(_ name: String, in folder: URL) -> URL?
}

struct DownloadPicker: DownloadPicking {
    func canWrite(in folder: URL) -> Bool { Browser.canWrite(in: folder) }

    func pick(_ name: String, in folder: URL) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = folder
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let file = panel.url else { return nil }
        return Browser.clearing(file)
    }
}
