import AppKit
import Combine
import EventDelivery
import WebKit
import XCTest
@testable import Search

/// Non-private tabs release their JPEGs after sleeping, then read the
/// same bytes on wake. A private tab never sends a JPEG to storage.
@MainActor
final class KeptPictureTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private let jpeg = Data((0..<4096).map { UInt8($0 % 251) })

    func testItIsReadBackFromItsFile() async throws {
        let kept = await testWindows.pageServices.pictures.keep(jpeg)
        XCTAssertTrue(kept.isOnDisk)
        XCTAssertEqual(kept.bytes, jpeg)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(kept.path)))
    }

    func testTheFileGoesWithThePicture() async throws {
        var kept: KeptPicture? = await testWindows.pageServices.pictures.keep(jpeg)
        let path = try XCTUnwrap(kept?.path)
        kept = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAPrivatePictureIsNeverWritten() async throws {
        let folder = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let writer = SleepingPictures(root: folder)
        let windows = isolatedWindows { $0.pages.pictures = writer }
        let tab = Tab(services: windows.pageServices, shy: true)
        let value = await tab.preparePicture(jpeg).presentedValue
        let kept = try XCTUnwrap(value)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(kept.isOnDisk)
        XCTAssertNil(kept.path)
        XCTAssertEqual(kept.bytes, jpeg)
    }

    func testASleepingTabKeepsItsPictureInAFileAndLosesItWhenItWakes() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let page = Tab(services: testWindows.pageServices, configuration: testWindows.pageServices.configuration(space: browser.spaceID))
        page.restore(url: URL(string: "https://example.com/kept")!, title: "Kept")
        browser.insert(page, at: browser.tabs.count)
        _ = page.web
        page.sleep(picture: await page.preparePicture(jpeg).presentedValue)
        XCTAssertEqual(page.keptPicture, jpeg)
        XCTAssertTrue(page.asleep)
        _ = page.wake()
        XCTAssertNil(page.keptPicture)
    }

    func testApplicationsKeepIndependentFoldersEvenAtTheSameTemporaryRoot() async throws {
        let root = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let first = isolatedWindows(folder: root)
        let second = isolatedWindows(folder: root)
        let sibling = first.makeWindow(record: WindowRecord())
        defer { sibling.closeAll() }
        let a = await first.pageServices.pictures.keep(jpeg)
        let b = await sibling.pageServices.pictures.keep(jpeg)
        let c = await second.pageServices.pictures.keep(Data([4]))
        func directory(_ picture: KeptPicture) throws -> URL {
            URL(fileURLWithPath: try XCTUnwrap(picture.path)).deletingLastPathComponent()
        }
        XCTAssertEqual(try directory(a), try directory(b))
        XCTAssertNotEqual(try directory(a), try directory(c))
        XCTAssertEqual(a.bytes, jpeg)
        XCTAssertEqual(b.bytes, jpeg)
        XCTAssertEqual(c.bytes, Data([4]))
    }

    func testOnlyAbandonedPicturesAreRemovedOnFirstWrite() async throws {
        let files = FileManager.default
        let root = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let previous = root.appendingPathComponent("run-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: previous, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let orphan = previous.appendingPathComponent(UUID().uuidString + ".jpg")
        let older = root.appendingPathComponent(UUID().uuidString + ".jpg")
        let other = root.appendingPathComponent("other.jpg")
        for url in [orphan, older, other] { try jpeg.write(to: url) }
        let writer = SleepingPictures(root: root)
        XCTAssertTrue(files.fileExists(atPath: orphan.path))
        var picture: KeptPicture? = await writer.keep(jpeg)
        XCTAssertFalse(files.fileExists(atPath: previous.path))
        XCTAssertFalse(files.fileExists(atPath: older.path))
        XCTAssertEqual(try Data(contentsOf: other), jpeg)
        let path = try XCTUnwrap(picture?.path)
        let replacement = await SleepingPictures(root: root).keep(Data([7]))
        XCTAssertEqual(picture?.bytes, jpeg)
        picture = nil
        XCTAssertFalse(files.fileExists(atPath: path))
        XCTAssertEqual(replacement.bytes, Data([7]))
    }

    func testAPictureOutlivesItsWriterAndAnUnavailableFolderFallsBackToMemory() async throws {
        let root = TestWorld.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let a = await SleepingPictures(root: root).keep(jpeg)
        XCTAssertTrue(a.isOnDisk)
        let b = await SleepingPictures(root: root).keep(Data([6]))
        XCTAssertTrue(b.isOnDisk)
        let unavailable = URL(fileURLWithPath: try XCTUnwrap(a.path))
        let c = await SleepingPictures(root: unavailable).keep(Data([8]))
        XCTAssertFalse(c.isOnDisk)
        XCTAssertEqual(c.bytes, Data([8]))
        XCTAssertEqual(a.bytes, jpeg)
        XCTAssertEqual(b.bytes, Data([6]))
    }

    @MainActor
    private final class PausedWriter: SleepingPictureStorage {
        let release = CurrentValueSubject<Bool, Never>(false)
        private(set) var waiting = false
        let destination = SleepingPictures(root: TestWorld.home.appendingPathComponent(UUID().uuidString))

        func keep(_ jpeg: Data) async -> KeptPicture {
            let stored = await destination.keep(jpeg)
            waiting = true
            for await ready in release.values where ready { break }
            return stored
        }
    }

    func testMovingTheTabDuringAWriteInvalidatesTheSleepRequest() async throws {
        _ = NSApplication.shared
        let writer = PausedWriter()
        let windows = isolatedWindows { $0.pages.pictures = writer }
        let browser = windows.makeWindow(record: WindowRecord())
        let next = windows.makeWindow(record: WindowRecord())
        defer { browser.closeAll(); next.closeAll() }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let tab = Tab(services: windows.pageServices, configuration: config)
        let address = try XCTUnwrap(URL(string: "https://example.com/old"))
        tab.setAddressOptimistically(address)
        let view = tab.web
        view.frame = NSRect(x: 0, y: 0, width: 360, height: 200)
        browser.prepare(tab)
        view.loadHTMLString("<title>Ready</title>Original", baseURL: address)
        for _ in 0..<100 where tab.loading || view.isLoading || view.title != "Ready" {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(view.title, "Ready")
        defer { writer.release.send(true) }
        let request = browser.sleep(tab, byHand: true)
        for _ in 0..<200 where !writer.waiting { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(writer.waiting)
        next.prepare(tab)
        writer.release.send(true)
        let reason = await request.presentedValue
        XCTAssertEqual(reason, "page changed")
        XCTAssertFalse(tab.asleep)
        XCTAssertFalse(tab.hasKeptPicture)
        XCTAssertTrue(tab.built === view)
    }
}
