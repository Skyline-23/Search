import Foundation

/// The sRGB preview WebKit supplies is premultiplied RGBA. A tie is
/// light. Keep transparent pixels premultiplied to match the original
/// preview, including on a window with a clear background.
public enum PageLuminance {
    // The conversion has only 256 possible inputs. Build this immutable
    // table once, instead of calling pow three times for each pixel.
    private static let linear = (0...255).map { channel -> Double in
        let v = Double(channel) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    public static func isDark(rgba pixels: [UInt8]) -> Bool? {
        guard !pixels.isEmpty, pixels.count.isMultiple(of: 4) else { return nil }
        let count = pixels.count / 4
        var light = 0
        let table = linear
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = table[Int(pixels[i])]
            let g = table[Int(pixels[i + 1])]
            let b = table[Int(pixels[i + 2])]
            if 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.35 {
                light += 1
                if light * 2 >= count { return false }
            } else if (i / 4 + 1 - light) * 2 > count {
                return true
            }
        }
        return light * 2 < count
    }
}
