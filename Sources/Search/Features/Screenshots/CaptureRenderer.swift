import AppKit
import ImageIO
import UniformTypeIdentifiers

/// WebKit hands over a PDF or an immutable bitmap. Each application
/// renders one at a time, so two windows don't rasterize 64 MP at once.
/// The temporary bitmap, PDF and encoders never reach a UI subscription.
actor CaptureRenderer {
    enum Source: Sendable {
        case pdf(Data, backing: CGFloat)
        case snapshot(CGImage, size: CGSize, cropped: Bool)
    }

    struct Image: Sendable {
        let png: Data
        let tiff: Data
        let size: CGSize
        let width: Int
        let height: Int
        let cropped: Bool
    }

    private struct Bitmap {
        let image: CGImage
        let size: CGSize
        let cropped: Bool
    }

    func render(_ source: Source) throws -> Image {
        try Task.checkCancellation()
        return try autoreleasepool {
            let bitmap: Bitmap
            switch source {
            case .pdf(let data, let backing):
                guard let page = Self.draw(pdf: data, backing: backing) else { throw Failure.page }
                bitmap = page
            case .snapshot(let image, let size, let cropped):
                bitmap = Bitmap(image: image, size: size, cropped: cropped)
            }
            try Task.checkCancellation()
            let rep = NSBitmapImageRep(cgImage: bitmap.image)
            if bitmap.size.width > 0, bitmap.size.height > 0 { rep.size = bitmap.size }
            guard let png = rep.representation(using: .png, properties: [:]) else { throw Failure.image }
            try Task.checkCancellation()
            guard let tiff = Self.tiff(bitmap) ?? rep.tiffRepresentation else { throw Failure.image }
            return Image(png: png, tiff: tiff, size: bitmap.size,
                         width: bitmap.image.width, height: bitmap.image.height, cropped: bitmap.cropped)
        }
    }

    enum Failure: String, LocalizedError {
        case page = "no page in the PDF"
        case image = "no PNG"

        var errorDescription: String? { rawValue }
    }

    /// The system TIFF writer grows its output in large allocations.
    /// Reserve the uncompressed pixel size once, with room for metadata.
    /// Capacity is a hint. ImageIO can still grow it for a larger profile.
    private static func tiff(_ bitmap: Bitmap) -> Data? {
        let cg = bitmap.image
        guard bitmap.size.width > 0, bitmap.size.height > 0,
              cg.bitsPerComponent == 8, cg.bitsPerPixel == 32,
              Double(cg.width) * Double(cg.height) <= SnapGeometry.budget,
              let data = NSMutableData(capacity: cg.width * cg.height * 4 + 64 * 1024),
              let destination = CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil)
        else { return nil }
        let properties: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: NSBitmapImageRep.TIFFCompression.none.rawValue],
            kCGImagePropertyDPIWidth: 72 * CGFloat(cg.width) / bitmap.size.width,
            kCGImagePropertyDPIHeight: 72 * CGFloat(cg.height) / bitmap.size.height,
        ]
        CGImageDestinationAddImage(destination, cg, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// The first page of a PDF, its top `size` points, as a bitmap at
    /// `scale` pixels a point, on white as the page's own ground is.
    private static func draw(pdf data: Data, backing: CGFloat) -> Bitmap? {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider), let first = document.page(at: 1) else { return nil }
        let box = first.getBoxRect(.mediaBox)
        guard let plan = SnapGeometry.raster(box.size, backing: backing) else { return nil }
        let (size, scale, cropped) = plan
        let wide = Int((size.width * scale).rounded(.down)), high = Int((size.height * scale).rounded(.down))
        guard wide > 0, high > 0, let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: wide, height: high))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        // PDF space runs up from the bottom: the page's top is lined up with
        // the bitmap's, so a page cut short keeps its top.
        context.translateBy(x: -box.minX, y: size.height - box.maxY)
        context.drawPDFPage(first)
        guard let cg = context.makeImage() else { return nil }
        return Bitmap(image: cg, size: size, cropped: cropped)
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
