import AppKit

/// Compare every pixel in the requested area. Identical bytes in the
/// same layout need no NSColor or colour space conversion. For anything
/// else, keep the existing device RGB comparison and its tolerance.
enum SnapshotDifference {
    static func count(_ first: NSBitmapImageRep, _ second: NSBitmapImageRep,
                      rows: Range<Int>? = nil, columns: Range<Int>? = nil) -> Int {
        let width = first.pixelsWide, height = first.pixelsHigh
        guard width == second.pixelsWide, height == second.pixelsHigh else { return Int.max }
        let scale = width / max(1, Int(first.size.width))
        func pixels(_ points: Range<Int>?, limit: Int) -> Range<Int> {
            guard let points else { return 0..<limit }
            return (points.lowerBound * scale..<points.upperBound * scale).clamped(to: 0..<limit)
        }
        let xs = pixels(columns, limit: width), ys = pixels(rows, limit: height)
        guard !xs.isEmpty, !ys.isEmpty else { return 0 }

        let packed = !first.isPlanar && !second.isPlanar
            && first.bitsPerSample == 8 && second.bitsPerSample == 8
            && first.bitsPerPixel == 32 && second.bitsPerPixel == 32
            && first.samplesPerPixel == second.samplesPerPixel && first.hasAlpha == second.hasAlpha
            && first.bitmapFormat == second.bitmapFormat && first.colorSpace == second.colorSpace
        let a = packed ? first.bitmapData : nil, b = packed ? second.bitmapData : nil
        var count = 0
        for y in ys {
            let left = a?.advanced(by: y * first.bytesPerRow)
            let right = b?.advanced(by: y * second.bytesPerRow)
            let start = xs.lowerBound * 4
            if let left, let right, memcmp(left + start, right + start, xs.count * 4) == 0 { continue }
            for x in xs {
                if let left, let right, memcmp(left + x * 4, right + x * 4, 4) == 0 { continue }
                guard let p = first.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      let q = second.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if abs(p.redComponent - q.redComponent) + abs(p.greenComponent - q.greenComponent)
                    + abs(p.blueComponent - q.blueComponent) > 0.06 { count += 1 }
            }
        }
        return count
    }
}
