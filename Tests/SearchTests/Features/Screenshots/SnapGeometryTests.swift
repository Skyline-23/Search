import AppKit
import XCTest
@testable import Search

/// AppKit drawing and pasteboard behavior. Geometry is covered by WebGeometryTests.
final class SnapGeometryTests: XCTestCase {
    func testTheFileIsNamedForTheTimeNotTheSite() {
        let date = Date(timeIntervalSince1970: 1_795_000_000)
        XCTAssertEqual(SnapGeometry.fileName(date, in: TimeZone(identifier: "UTC")!), "Capture 2026-11-18 at 11.06.40.png")
    }

    func testTheCopyIsAPNGAndAPrivateTabsIsTransient() throws {
        let image = NSImage(size: NSSize(width: 4, height: 3), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let data = try XCTUnwrap(SnapGeometry.png(image))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data.png))
        XCTAssertEqual(rep.size, NSSize(width: 4, height: 3))

        let board = NSPasteboard(name: NSPasteboard.Name("search.snap.test.\(getpid())"))
        defer { board.releaseGlobally() }
        SnapGeometry.copy(png: data.png, tiff: data.tiff, passing: true, to: board)
        XCTAssertEqual(board.data(forType: .png), data.png)
        XCTAssertNotNil(board.data(forType: .tiff))
        XCTAssertNotNil(board.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))

        SnapGeometry.copy(png: data.png, tiff: data.tiff, passing: false, to: board)
        XCTAssertNil(board.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))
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

        let drawn = try XCTUnwrap(SnapGeometry.draw(pdf: data as Data, backing: 2))
        XCTAssertEqual(drawn.image.size, NSSize(width: 100, height: 3000))
        XCTAssertFalse(drawn.cropped)
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(drawn.image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        XCTAssertEqual(rep.pixelsWide, 200)
        XCTAssertEqual(rep.pixelsHigh, 6000)
        let top = try XCTUnwrap(rep.colorAt(x: 100, y: 20)?.usingColorSpace(.sRGB))
        let middle = try XCTUnwrap(rep.colorAt(x: 100, y: 3000)?.usingColorSpace(.sRGB))
        let bottom = try XCTUnwrap(rep.colorAt(x: 100, y: 5980)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(top.greenComponent, 0.8); XCTAssertLessThan(top.redComponent, 0.4)
        XCTAssertGreaterThan(middle.blueComponent, 0.9)
        XCTAssertGreaterThan(bottom.redComponent, 0.8); XCTAssertLessThan(bottom.greenComponent, 0.4)
    }
}

/// Copy captures only (idea 1250): off unless asked for, so a capture is
/// still copied and saved; on, it is only copied and no file is named.
@MainActor
final class SnapCopyOnlyTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testOffUnlessAskedForAndAChoiceStands() {
        let key = "pages.capture.copyOnly"
        let store = isolatedSettings()
        XCTAssertFalse(isolatedPreferences(store: store).copiesCapturesOnly)
        XCTAssertNil(store.object(forKey: key), "nothing written just for reading it")
        store.set(true, forKey: key)
        XCTAssertTrue(isolatedPreferences(store: store).copiesCapturesOnly)
    }

    func testCopyOnlyNamesNoFile() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("snap-copy-only-\(UUID().uuidString)")
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertNil(SnapGeometry.file(copyOnly: true, in: folder, at: date))
        let file = try XCTUnwrap(SnapGeometry.file(copyOnly: false, in: folder, at: date))
        XCTAssertEqual(file.deletingLastPathComponent().path, folder.path)
        XCTAssertEqual(file.lastPathComponent, SnapGeometry.fileName(date))
    }

    func testTheRowSitsUnderCapturePages() throws {
        let row = try XCTUnwrap(SettingsIndex.item("pages.capture.copyOnly"))
        // Capture is built in since 27 Nov 2026: the row is a line of
        // Capture and Hide Elements, under Browsing's Advanced.
        XCTAssertEqual(row.within, "pages.extras")
        XCTAssertTrue(row.advanced)
        XCTAssertEqual(row.group, "pages")
        XCTAssertEqual(row.keys, ["pages.capture.copyOnly"])
        let prefs = isolatedPreferences()
        prefs.capturesPages = false
        XCTAssertFalse(SettingsIndex.applies(row, prefs), "nothing to copy with Capture pages off")
        prefs.capturesPages = true
        XCTAssertTrue(SettingsIndex.applies(row, prefs))
    }
}
