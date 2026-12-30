import Foundation
import PageRendering

/// File naming and destinations belong to Search. The inspector and the
/// application share the renderer but never a queue of pending captures.
extension CaptureRenderer {
    enum Destination: Sendable {
        case clipboard
        case file(URL)
        case folder(URL, at: Date)

        init(copyOnly: Bool, in folder: URL, at date: Date = Date()) {
            self = copyOnly ? .clipboard : .folder(folder, at: date)
        }
    }

    /// Resolve a free name immediately before the write, on the same
    /// actor as every other capture. Retain only the PNG while saving.
    func save(_ png: Data, to destination: Destination) throws -> URL? {
        try Task.checkCancellation()
        let url: URL
        switch destination {
        case .clipboard: return nil
        case .file(let file): url = file
        case .folder(let folder, let date):
            url = Browser.free(SnapGeometry.fileName(date), in: folder)
        }
        try png.write(to: url, options: .atomic)
        return url
    }
}
