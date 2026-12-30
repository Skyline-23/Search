import AppKit
import Combine
import EventDelivery
import WebKit
import XCTest
@testable import Search

/// Waking a sleeping tab: the page loads the moment its view is in a window,
/// not on the next tick of a timer, and the picture of the old page comes off
/// once the new one has drawn, not half a second after it arrived. Nothing
/// is shown: the window is far off every screen.
@MainActor
final class WakeLatencyTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private var browser: Browser!
    private var window: NSWindow!
    private var server: LocalPageServer!
    private var watching: Set<AnyCancellable> = []

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        browser = testWindows.makeWindow(record: WindowRecord())
        window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 800, height: 600),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        // The second time a page is asked for, it stops after its first
        // words and never finishes: loaded, drawn, and not done, as a page
        // with a slow picture or script is for seconds after it shows.
        let words = String(repeating: "A page that has drawn something to look at. ", count: 200)
        let body = "<!doctype html><title>Woken</title><body style='margin:0'><p>\(words)</p>"
        server = try LocalPageServer([
            "/page": .init(type: "text/html", body: body, headers: ["Cache-Control": "no-store"], holdOnReload: true)
        ])

    }

    override func tearDown() async throws {
        watching = []
        server.stop()
        browser.closeAll()
        window.close()
        browser = nil
        window = nil
        server = nil
        try await super.tearDown()
    }

    /// The stage's part, done by hand: the view in the window at the window's size.
    private func attach(_ tab: Tab) {
        let page = tab.web
        // A window far off every screen counts as hidden to WebKit, which
        // then lays nothing out; the page is to see itself shown.
        let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if page.responds(to: occlusion) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(page.method(for: occlusion), to: Setter.self)(page, occlusion, false)
        }
        page.frame = window.contentView?.bounds ?? .zero
        window.contentView?.addSubview(page)
    }

    /// WebKit and the deferred wake both need the main queue. A nested
    /// run loop inside an async test cannot drain that queue.
    private func wait(for seconds: TimeInterval, until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !done(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A tab that has been somewhere and is put to sleep with a picture, as
    /// the browser does after half an hour.
    private func asleep() async throws -> Tab {
        let tab = browser.benchOpen(server.url("/page"))
        attach(tab)
        try await wait(for: 10) { tab.built?.isLoading == false && tab.built?.url?.path == "/page" }
        XCTAssertEqual(tab.built?.url?.path, "/page")
        XCTAssertEqual(tab.built?.isLoading, false)
        XCTAssertEqual(server.requests.filter { $0 == "/page" }.count, 1)
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let jpeg = try XCTUnwrap(rep.representation(using: .jpeg, properties: [:]))
        tab.sleep(picture: await tab.preparePicture(jpeg).presentedValue)
        XCTAssertTrue(tab.asleep)
        return tab
    }

    /// The load is asked for in the run loop's next turn after the view lands
    /// in a window. Waiting for a timer to look again, it was asked for at
    /// the timer's next tick, 20 ms after the wake, however soon the stage
    /// had the view in place.
    func testAWokenPageLoadsAsSoonAsItsViewIsInAWindow() async throws {
        let tab = try await asleep()
        tab.wake()
        attach(tab)
        XCTAssertFalse(tab.web.isLoading, "not in the very step the view lands (see PageView.viewDidMoveToWindow)")
        // The main queue's next turn, and nothing else: a block queued now
        // runs after the one the view's landing queued, before any timer's
        // tick. Counted in turns, not milliseconds, which a busy Mac (or a
        // test body that is itself a block on the main queue, where turning
        // the run loop by hand runs none of them) made fail.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertTrue(tab.web.isLoading, "The page should be asked for as the view lands, not on a timer's tick")
    }

    /// A view nobody puts in a window still loads, once the second the wait
    /// is bounded at is up.
    func testAWokenPageWithNoStageLoadsAfterAboutASecond() async throws {
        let tab = try await asleep()
        let before = server.requests.filter({ $0 == "/page" }).count
        tab.wake()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(server.requests.filter({ $0 == "/page" }).count, before, "It waits for a window first")
        try await wait(for: 4) { server.requests.filter({ $0 == "/page" }).count > before }
        XCTAssertGreaterThan(server.requests.filter({ $0 == "/page" }).count, before, "It loads all the same, with no window to wait for")
    }

    /// The picture of the old page goes once the page has drawn under it,
    /// where it stayed until half a second after the page arrived whatever
    /// the page had done by then. The load here never finishes, so nothing
    /// else takes the picture off before the half second does.
    func testTheWakePictureComesOffOnceThePageHasDrawn() async throws {
        let tab = try await asleep()
        var drawn: CFTimeInterval?
        var off: CFTimeInterval?
        tab.$painted.dropFirst().sink { if $0, drawn == nil { drawn = CACurrentMediaTime() } }.store(in: &watching)
        tab.$cover.dropFirst().sink { if $0 == nil, off == nil { off = CACurrentMediaTime() } }.store(in: &watching)

        tab.wake()
        XCTAssertNotNil(tab.cover, "The picture covers the page while it comes back")
        attach(tab)
        try await wait(for: 6) { off != nil }

        let first = try XCTUnwrap(drawn, "The page never drew")
        let gone = try XCTUnwrap(off, "The picture never came off")
        XCTAssertTrue(tab.built?.isLoading == true, "The load is meant to still be going, so only the first frame can have done it")
        XCTAssertGreaterThanOrEqual(gone, first, "Not before there is a page to see")
        XCTAssertLessThan(gone - first, 0.3, "The picture stayed on long after the page had drawn")
    }
}
