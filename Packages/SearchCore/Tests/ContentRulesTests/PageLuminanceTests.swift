import ContentRules
import XCTest

final class PageLuminanceTests: XCTestCase {
    func testEmptyAndPartialPixelsHaveNoAnswer() {
        for length in [0, 1, 2, 3, 5, 6, 7] {
            XCTAssertNil(PageLuminance.isDark(rgba: Array(repeating: 0, count: length)))
        }
    }

    func testDarkRequiresAStrictMajority() {
        let black: [UInt8] = [0, 0, 0, 255]
        let white: [UInt8] = [255, 255, 255, 255]
        XCTAssertEqual(PageLuminance.isDark(rgba: black + white), false)
        XCTAssertEqual(PageLuminance.isDark(rgba: white + black), false)
        XCTAssertEqual(PageLuminance.isDark(rgba: black + white + black), true)
        XCTAssertEqual(PageLuminance.isDark(rgba: white + black + white), false)
        XCTAssertEqual(PageLuminance.isDark(rgba: [0, 0, 0, 0]), true)
        XCTAssertEqual(PageLuminance.isDark(rgba: [0, 255, 0, 255]), false)
        XCTAssertEqual(PageLuminance.isDark(rgba: [255, 0, 255, 255]), true)
    }

    func testAllGrayLevelsAndMixedPreviewSizesMatchTheOriginalRule() {
        func linear(_ c: UInt8) -> Double {
            let v = Double(c) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func check(_ pixels: [UInt8]) {
            var lit = 0
            for i in stride(from: 0, to: pixels.count, by: 4)
            where 0.2126 * linear(pixels[i]) + 0.7152 * linear(pixels[i + 1]) + 0.0722 * linear(pixels[i + 2]) > 0.35 {
                lit += 1
            }
            XCTAssertEqual(PageLuminance.isDark(rgba: pixels), lit * 2 < pixels.count / 4)
        }

        var page = [UInt8]()
        var seed: UInt32 = 235
        func channel() -> UInt8 {
            seed = 1664525 &* seed &+ 1013904223
            return UInt8(seed >> 24)
        }
        for gray in UInt8.min...UInt8.max {
            check([gray, gray, gray, 255])
            page += [channel(), channel(), channel(), 255]
            check(page)
        }
        for _ in 256..<(48 * 32) { page += [channel(), channel(), channel(), 255] }
        check(page)
    }
}
