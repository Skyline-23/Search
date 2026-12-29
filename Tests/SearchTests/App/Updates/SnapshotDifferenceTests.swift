import AppKit
import XCTest

final class SnapshotDifferenceTests: XCTestCase {
    private func image(padding: Int, alpha: Bool = true) throws -> NSBitmapImageRep {
        let stride = alpha ? 4 : 3
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 12,
            bitsPerSample: 8, samplesPerPixel: stride, hasAlpha: alpha, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 16 * stride + padding, bitsPerPixel: 8 * stride))
        rep.size = NSSize(width: 8, height: 6)
        memset(try XCTUnwrap(rep.bitmapData), 255, rep.bytesPerRow * rep.pixelsHigh)
        return rep
    }

    func testPaddedRowsAndPointBoundsUseTheOriginalColourTolerance() throws {
        let a = try image(padding: 0)
        let b = try image(padding: 16)
        XCTAssertEqual(SnapshotDifference.count(a, b), 0)
        let red = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)
        b.setColor(red, atX: 0, y: 0)
        b.setColor(red, atX: 15, y: 11)
        b.setColor(NSColor(deviceRed: 0.96, green: 1, blue: 1, alpha: 1), atX: 4, y: 5)
        XCTAssertEqual(SnapshotDifference.count(a, b), 2)
        XCTAssertEqual(SnapshotDifference.count(a, b, rows: 0..<1), 1)
        XCTAssertEqual(SnapshotDifference.count(a, b, rows: 5..<6, columns: 7..<8), 1)
        XCTAssertEqual(SnapshotDifference.count(a, b, columns: 1..<7), 0)
        XCTAssertEqual(SnapshotDifference.count(a, b, rows: 7..<8), 0)
    }

    func testDifferentFormatsCompareUsingDeviceRGB() throws {
        let a = try image(padding: 4)
        let b = try image(padding: 8, alpha: false)
        XCTAssertEqual(SnapshotDifference.count(a, b), 0)
        b.setColor(NSColor(deviceRed: 0.92, green: 1, blue: 1, alpha: 1), atX: 7, y: 2)
        XCTAssertEqual(SnapshotDifference.count(a, b), 1)
    }
}
