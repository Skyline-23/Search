import AppKit
import PageRendering
import XCTest
@testable import Search

/// AppKit drawing and pasteboard behavior. Geometry is covered by WebGeometryTests.
final class SnapGeometryTests: XCTestCase {
    func testTheFileIsNamedForTheTimeNotTheSite() {
        let date = Date(timeIntervalSince1970: 1_795_000_000)
        XCTAssertEqual(SnapGeometry.fileName(date, in: TimeZone(identifier: "UTC")!), "Capture 2026-11-18 at 11.06.40.png")
    }

    @MainActor func testTheCopyIsAPNGAndAPrivateTabsIsTransient() async throws {
        let image = NSImage(size: NSSize(width: 4, height: 3), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let data = try await CaptureRenderer().render(.snapshot(cg, size: image.size, cropped: false))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data.png))
        XCTAssertEqual(rep.size, NSSize(width: 4, height: 3))

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        SnapGeometry.copy(png: data.png, tiff: data.tiff, passing: true, to: board)
        XCTAssertEqual(board.data(forType: .png), data.png)
        XCTAssertNotNil(board.data(forType: .tiff))
        XCTAssertNotNil(board.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))

        SnapGeometry.copy(png: data.png, tiff: data.tiff, passing: false, to: board)
        XCTAssertNil(board.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))
    }

    func testSameSecondCapturesUseDistinctNamesAndCopyOnlySkipsDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let encoder = CaptureRenderer()
        let neither = try await encoder.save(Data([9]), to: .clipboard)
        XCTAssertNil(neither)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        let same = CaptureRenderer.Destination.folder(folder, at: Date(timeIntervalSince1970: 0))
        async let first = encoder.save(Data([1]), to: same)
        async let second = encoder.save(Data([2]), to: same)
        let results = try await (first, second)
        XCTAssertNotEqual(results.0, results.1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(results.0)), Data([1]))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(results.1)), Data([2]))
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

    func testClosingCancelsOnlyThisWindowsCaptureRequests() {
        let windows = isolatedWindows()
        let one = windows.makeWindow(record: WindowRecord())
        let two = windows.makeWindow(record: WindowRecord())
        XCTAssertNil(one.activeCapture)
        XCTAssertNil(two.activeCapture)
        let a = Task { @MainActor in }
        let b = Task { @MainActor in }
        one.capture.requests[UUID()] = a
        two.capture.requests[UUID()] = b
        one.closeAll()
        XCTAssertTrue(a.isCancelled)
        XCTAssertFalse(b.isCancelled)
        XCTAssertTrue(one.capture.requests.isEmpty)
        XCTAssertEqual(two.capture.requests.count, 1)
        two.closeAll()
        XCTAssertTrue(b.isCancelled)
    }

    func testProbeClipboardAndLastResultHaveWindowLifetimes() throws {
        let left = isolatedWindows()
        let right = isolatedWindows()
        let first = left.makeWindow(record: WindowRecord())
        let second = left.makeWindow(record: WindowRecord())
        let other = right.makeWindow(record: WindowRecord())
        defer { first.closeAll(); second.closeAll(); other.closeAll() }
        let a = try XCTUnwrap(first.capture.probe)
        let b = try XCTUnwrap(second.capture.probe)
        let c = try XCTUnwrap(other.capture.probe)
        a.last = (.page, .failure("cancelled"))
        XCTAssertNil(b.last)
        XCTAssertNil(c.last)
        XCTAssertEqual(Set([a.board.name, b.board.name, c.board.name]).count, 3)
        XCTAssertNotEqual(a.board.name, .general)
        XCTAssertNotEqual(a.folder, c.folder)
        XCTAssertTrue(first.pageCaptures === second.pageCaptures)
        XCTAssertFalse(first.pageCaptures === other.pageCaptures)
    }

    func testOffUnlessAskedForAndAChoiceStands() {
        let key = "pages.capture.copyOnly"
        let store = isolatedSettings()
        XCTAssertFalse(isolatedPreferences(store: store).copiesCapturesOnly)
        XCTAssertNil(store.object(forKey: key), "nothing written just for reading it")
        store.set(true, forKey: key)
        XCTAssertTrue(isolatedPreferences(store: store).copiesCapturesOnly)
    }

    func testCopyOnlyNamesNoFile() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("snap-copy-only-\(UUID().uuidString)")
        let date = Date(timeIntervalSince1970: 0)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = CaptureRenderer()
        let png = Data([42])
        let skipped = try await renderer.save(png, to: .init(copyOnly: true, in: folder, at: date))
        XCTAssertNil(skipped)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        let saved = try await renderer.save(png, to: .init(copyOnly: false, in: folder, at: date))
        let file = try XCTUnwrap(saved)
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
