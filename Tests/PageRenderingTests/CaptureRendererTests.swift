import AppKit
import PageRendering
import XCTest

/// Exercises real AppKit encoders without launching Search or WebKit.
final class CaptureRendererTests: XCTestCase {
    func testInvalidPDFDoesNotProduceACapture() throws {
        do {
            _ = try PageRaster.render(.pdf(Data(), backing: 1))
            XCTFail("An empty PDF must not be copied or saved")
        } catch let error as PageRaster.Failure {
            XCTAssertEqual(error, .page)
        }
    }

    /// A tall page as WebKit's PDF has it: green at its top, red at its
    /// bottom, and both in the picture, the right way up.
    func testThePDFsBottomIsDrawnNotLeftWhite() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 3000)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        pdf.fill(CGRect(x: 0, y: 0, width: 100, height: 200))       // the bottom
        pdf.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        pdf.fill(CGRect(x: 0, y: 2900, width: 100, height: 100))    // the top
        pdf.endPDFPage()
        pdf.closePDF()

        let source = PageRaster.Source.pdf(data as Data, backing: 2)
        let drawn = try PageRaster.render(source)
        let png = try PageRaster.png(source)
        XCTAssertEqual(png, drawn.png)
        XCTAssertEqual(drawn.size, NSSize(width: 100, height: 3000))
        XCTAssertFalse(drawn.cropped)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: drawn.png))
        let tiff = try XCTUnwrap(NSBitmapImageRep(data: drawn.tiff))
        XCTAssertEqual(tiff.size.width, drawn.size.width, accuracy: 0.1)
        XCTAssertEqual(tiff.size.height, drawn.size.height, accuracy: 0.1)
        XCTAssertEqual(tiff.pixelsWide, drawn.width)
        XCTAssertEqual(tiff.pixelsHigh, drawn.height)
        for y in [20, 3000, 5980] {
            XCTAssertEqual(rep.colorAt(x: 100, y: y)?.usingColorSpace(.sRGB),
                           tiff.colorAt(x: 100, y: y)?.usingColorSpace(.sRGB))
        }
        XCTAssertEqual(rep.pixelsWide, 200)
        XCTAssertEqual(rep.pixelsHigh, 6000)
        let top = try XCTUnwrap(rep.colorAt(x: 100, y: 20)?.usingColorSpace(.sRGB))
        let middle = try XCTUnwrap(rep.colorAt(x: 100, y: 3000)?.usingColorSpace(.sRGB))
        let bottom = try XCTUnwrap(rep.colorAt(x: 100, y: 5980)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(top.greenComponent, 0.8); XCTAssertLessThan(top.redComponent, 0.4)
        XCTAssertGreaterThan(middle.blueComponent, 0.9)
        XCTAssertGreaterThan(bottom.redComponent, 0.8); XCTAssertLessThan(bottom.greenComponent, 0.4)
    }

    func testInvalidScaleCannotAllocateAPartialBitmap() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 16, height: 16)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.endPDFPage()
        pdf.closePDF()
        for scale in [CGFloat.nan, 0, -1] {
            do {
                _ = try PageRaster.png(.pdf(data as Data, backing: scale))
                XCTFail("An invalid size must be rejected")
            } catch let error as PageRaster.Failure {
                XCTAssertEqual(error, .page)
            }
        }
    }
}
