import AppKit
import WebKit
import XCTest
@testable import Search

/// The window's glass: its blur must follow the view's size at once.
@MainActor
final class GlassPanesTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testTwoPresentationsInOneWindowDoNotSharePanes() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: -20_000, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        let left = WindowGlass(), right = WindowGlass()
        let pane = GlassPanes(frame: frame)
        pane.owner = left
        window.contentView?.addSubview(pane)
        XCTAssertEqual(left.report(in: window).count, 1)
        XCTAssertTrue(right.report(in: window).isEmpty)
        pane.owner = right
        XCTAssertTrue(left.report(in: window).isEmpty)
        XCTAssertEqual(right.report(in: window).count, 1)
        pane.removeFromSuperview()
        XCTAssertTrue(right.report(in: window).isEmpty)
    }

    func testWholeBlurFollowsTheViewsSize() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let owner = WindowGlass()
        let glass = GlassPanes(frame: .zero)
        glass.owner = owner
        window.contentView?.addSubview(glass)

        glass.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        glass.layoutSubtreeIfNeeded()
        var r = owner.report(in: window)[0]
        XCTAssertEqual(r["hole"] as? [Double], [])
        XCTAssertEqual((r["panes"] as? [[Double]])?.first, [0, 0, 800, 600], "blur whole at once, not 0.3 s later")

        glass.frame.size = NSSize(width: 1000, height: 700)
        glass.layoutSubtreeIfNeeded()
        r = owner.report(in: window)[0]
        XCTAssertEqual((r["panes"] as? [[Double]])?.first, [0, 0, 1000, 700])
    }

    /// With the column folded, the page fills the window and the blur's hole
    /// is cut around it. Bringing the column back over that page must make
    /// the blur whole at once, or the column lies over the old hole with no
    /// glass of its own and the desktop shows through unblurred.
    func testUnfoldingClearsTheHoleAtOnce() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        let frame = root.bounds
        let stage = StageView(frame: frame)
        stage.wantsLayer = true
        root.addSubview(stage)
        window.orderFront(nil)
        root.layoutSubtreeIfNeeded()
        stage.layoutSubtreeIfNeeded()
        let web = WKWebView(frame: frame)
        web.wantsLayer = true
        web.setValue(true, forKey: "drawsBackground")
        stage.addSubview(web)
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        browser.window = window
        let owner = browser.panePresentation.glass
        let glass = GlassPanes(frame: frame)
        glass.owner = owner
        root.addSubview(glass)
        glass.layoutSubtreeIfNeeded()
        glass.unsettle()
        try await Task.sleep(for: .seconds(GlassPanes.calm + 0.15))
        let folded = owner.report(in: window)[0]
        XCTAssertFalse((folded["hole"] as? [Double] ?? []).isEmpty,
                       "the page fills the window, so the hole is cut: \(folded["why"] ?? "?")")

        let prefs = testWindows.preferences
        let previous = prefs.sidebar
        defer { prefs.sidebar = previous }
        prefs.sidebar = true
        browser.moveColumn(out: true, .folded(false))
        let out = owner.report(in: window)[0]
        XCTAssertEqual(out["hole"] as? [Double], [], "the blur is whole again as the column comes out")
        XCTAssertEqual((out["panes"] as? [[Double]])?.first,
                       [0, 0, Double(frame.width), Double(frame.height)])
    }
}
