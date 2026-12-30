import Foundation
import PageRendering

/// One worker per application, so two windows never rasterize 64 MP
/// at once. Keep the save operation on the same executor.
actor CaptureRenderer {
    typealias Source = PageRaster.Source
    typealias Failure = PageRaster.Failure

    func render(_ source: Source) throws -> PageRaster.Image {
        try PageRaster.render(source)
    }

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
