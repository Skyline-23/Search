import Combine
import AppKit
import XCTest
@testable import Search

/// Profiles in one window, in full screen: the two windows stay where they
/// are and the browsers trade them (Browsers.rehost). Nothing reaches the
/// screen: the windows are tucked ones, never ordered in.
@MainActor
final class OneWindowRehostTests: WindowTestCase {
    private var registry: Browsers { testWindows }

    override class func setUp() { TestWorld.enter(); super.setUp() }

    /// What a window's slot draws, bottom to top.
    private func drawn(_ window: NSWindow) -> [Browser]? {
        registry.slot(of: window)?.shown.map(\.browser)
    }

    /// Each browser's live view in a window, bottom to top: the objects
    /// themselves, so a view made again would show.
    private func views(_ window: NSWindow) -> [ObjectIdentifier] {
        registry.slot(of: window)?.shown.map(ObjectIdentifier.init) ?? []
    }

    /// `next` and `current` traded, the leaving view's move done at once
    /// rather than on the next turn.
    private func trade(_ next: Browser, over current: Browser) {
        registry.rehost(next, over: current)
        next.window.flatMap(registry.slot(of:))?.endMove()
    }

    /// Sample inside the queued event, before waiting for the caller to
    /// resume. A nested XCTest wait here used to hold up the main queue
    /// whose next turn it was supposed to observe.
    private var nextTurn: Publishers.ReceiveOn<Just<Void>, DispatchQueue> {
        Just(()).receive(on: DispatchQueue.main)
    }

    private func sample<P: Publisher>(_ result: P) async -> P.Output? where P.Failure == Never {
        for await value in result.eraseToAnyPublisher().values { return value }
        XCTFail("The queued window event finished without a snapshot")
        return nil
    }

    private final class Moves: NSView {
        var count = 0
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            count += 1
        }
    }

    func testRehostTradesWindows() throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window), wb = try XCTUnwrap(b.window)
        let before = wa.contentView
        trade(b, over: a)
        XCTAssertTrue(b.window === wa && a.window === wb)
        XCTAssertTrue(wa.contentView === before, "the window keeps its host; its slot changes")
        XCTAssertEqual(drawn(wa), [b])
        XCTAssertEqual(drawn(wb), [a])
        XCTAssertEqual(wa.frame.width, 900, "windows don't move")
    }

    /// The window on screen takes b's own view, moved in under a's, and a's
    /// is hidden in the same turn: the next frame shows b alone, as the
    /// swap out of full screen does. a's web views stay in it, so the other
    /// window takes a's view on the next turn.
    func testRehostHidesTheLeavingViewAndMovesItNextTurn() async throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window), wb = try XCTUnwrap(b.window)
        let va = try XCTUnwrap(registry.slot(of: wa)?.shown.first), vb = try XCTUnwrap(registry.slot(of: wb)?.shown.first)
        registry.rehost(b, over: a)
        XCTAssertTrue(b.window === wa && a.window === wb, "the bookkeeping at once")
        XCTAssertEqual(drawn(wa), [b, a], "b's view under a's")
        XCTAssertEqual(views(wa), [ObjectIdentifier(vb), ObjectIdentifier(va)], "the same views, moved")
        XCTAssertTrue(va.isHidden, "a's hidden in the same turn")
        XCTAssertFalse(vb.isHidden)
        XCTAssertEqual(drawn(wb), [], "nothing of a's in the other window yet")
        let after = await sample(nextTurn.map { [self] in (views(wa), views(wb), va.isHidden) })
        XCTAssertEqual(after?.0, [ObjectIdentifier(vb)], "only b's on screen")
        XCTAssertEqual(after?.1, [ObjectIdentifier(va)], "a's own view, not a new one, after one turn")
        XCTAssertEqual(after?.2, false, "shown again where it went")
    }

    /// The one leaving stays put in the window on screen, hidden, until it
    /// moves on the next turn: taken out and put back, its view appeared
    /// there again, taking the keyboard and its key monitor back in a
    /// window that is no longer its browser's.
    func testTheLeavingViewStaysPutUntilItsMove() async throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window)
        let va = try XCTUnwrap(registry.slot(of: wa)?.shown.first)
        let moves = Moves()
        va.addSubview(moves)
        moves.count = 0
        registry.rehost(b, over: a)
        XCTAssertEqual(moves.count, 0, "a's view never left the window on screen")
        XCTAssertTrue(va.superview === registry.slot(of: wa))
        let count = await sample(nextTurn.map { moves.count })
        XCTAssertEqual(count, 2, "out of the window on screen and into the other, once")
    }

    /// Rows on their way in (SpaceSwipe.ready): the move waits for them to
    /// stand still rather than taking the main thread a turn later, which
    /// stalled their glide at its start; ended by their landing.
    func testTheMoveWaitsForTheRowsComingIn() async throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window), wb = try XCTUnwrap(b.window)
        let va = try XCTUnwrap(registry.slot(of: wa)?.shown.first)
        b.spaceSwipe = 40
        defer { b.spaceSwipe = 0 }
        registry.rehost(b, over: a)
        XCTAssertFalse(va.isHidden, "a's over b's until b's first frame is drawn")
        let behind = await sample(nextTurn.map { [self] in views(wb) })
        XCTAssertEqual(behind, [], "not moved a turn later while the rows come")
        registry.slot(of: wa)?.revealComing()
        XCTAssertTrue(va.isHidden, "hidden as the rows set off")
        registry.slot(of: wa)?.endMove()
        XCTAssertEqual(views(wb), [ObjectIdentifier(va)], "moved once they stand still")
        XCTAssertFalse(va.isHidden)
    }

    /// The leaving rows stay out while the leaving view still shows over the
    /// coming one: put back in place then, they flashed in for a frame or two.
    /// They come back once the view is hidden, or moved if that came first.
    func testTheLeavingRowsStayOutWhileTheLeavingViewShows() throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window)
        let va = try XCTUnwrap(registry.slot(of: wa)?.shown.first)
        a.spaceSwipe = -120
        b.spaceSwipe = 40
        defer { a.spaceSwipe = 0; b.spaceSwipe = 0 }
        registry.rehost(b, over: a)
        XCTAssertEqual(a.spaceSwipe, -120, "still out while its view shows")
        XCTAssertFalse(va.isHidden)
        registry.slot(of: wa)?.revealComing()
        XCTAssertTrue(va.isHidden)
        XCTAssertEqual(a.spaceSwipe, 0, "back in place once hidden")
    }

    /// The move before the reveal (a second trade, a close): the rows back in
    /// place as the view goes to the tucked window, shown there.
    func testTheLeavingRowsComeBackWhenTheMoveComesFirst() throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window), wb = try XCTUnwrap(b.window)
        let va = try XCTUnwrap(registry.slot(of: wa)?.shown.first)
        a.spaceSwipe = -120
        b.spaceSwipe = 40
        defer { a.spaceSwipe = 0; b.spaceSwipe = 0 }
        registry.rehost(b, over: a)
        registry.slot(of: wa)?.endMove()
        XCTAssertEqual(a.spaceSwipe, 0)
        XCTAssertEqual(views(wb), [ObjectIdentifier(va)])
        XCTAssertFalse(va.isHidden)
    }

    /// The move ended early (a second trade, a close): at once, the view
    /// shown again where it goes.
    func testEndingTheMoveMovesTheLeavingViewAtOnce() throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window), wb = try XCTUnwrap(b.window)
        let va = try XCTUnwrap(registry.slot(of: wa)?.shown.first)
        registry.rehost(b, over: a)
        registry.slot(of: wa)?.endMove()
        XCTAssertEqual(drawn(wa), [b])
        XCTAssertEqual(views(wb), [ObjectIdentifier(va)])
        XCTAssertFalse(va.isHidden, "never left hidden")
    }

    /// Switched back before the move's turn: the first move ends at once,
    /// the second waits its turn, and each browser ends in its own window
    /// with its own view, none made again and none left hidden.
    func testRehostBackBeforeTheMove() async throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window), wb = try XCTUnwrap(b.window)
        let va = try XCTUnwrap(registry.slot(of: wa)?.shown.first), vb = try XCTUnwrap(registry.slot(of: wb)?.shown.first)
        let before = (views(wa), views(wb))
        registry.rehost(b, over: a)
        registry.rehost(a, over: b)
        XCTAssertTrue(a.window === wa && b.window === wb)
        XCTAssertEqual(drawn(wa), [a, b], "a's view back under b's, b's hidden")
        XCTAssertFalse(va.isHidden, "a's shown again as it came back")
        XCTAssertTrue(vb.isHidden)
        XCTAssertEqual(drawn(wb), [])
        await afterTheMove(in: wa, registry: registry)
        XCTAssertEqual(views(wa), before.0, "no view made again")
        XCTAssertEqual(views(wb), before.1)
        XCTAssertFalse(va.isHidden || vb.isHidden, "none left hidden")
    }

    /// The one leaving closed before its move (a deleted profile's): the
    /// move ends at once and puts nothing of it in the window it was given.
    func testRehostThenDiscardBeforeTheMove() async throws {
        let (a, b) = tuckedPair(in: registry)
        let wb = try XCTUnwrap(b.window)
        let wa = try XCTUnwrap(a.window)
        let va = try XCTUnwrap(registry.slot(of: wa)?.shown.first)
        registry.rehost(b, over: a)
        registry.discard(a)
        XCTAssertEqual(drawn(wa), [b], "the move ended at once")
        XCTAssertFalse(va.isHidden, "never left hidden, even going nowhere")
        XCTAssertEqual(drawn(wb), [])
        // Allow the cancelled move to run if it is still scheduled.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(drawn(wb), [])
    }

    /// Neither window keeps offering the other profile's page to Handoff:
    /// the moved view offers again only for a browser with a tab in front.
    func testRehostWithdrawsHandoff() throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window), wb = try XCTUnwrap(b.window)
        wa.userActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        wb.userActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        registry.rehost(b, over: a)
        XCTAssertNil(wa.userActivity)
        XCTAssertNil(wb.userActivity)
    }

    func testRehostTwiceGoesBack() throws {
        let (a, b) = tuckedPair(in: registry)
        let wa = try XCTUnwrap(a.window), wb = try XCTUnwrap(b.window)
        registry.rehost(b, over: a)
        registry.rehost(a, over: b)
        XCTAssertTrue(a.window === wa && b.window === wb)
    }

    func testRehostKeepsTuckedOnTheBrowsers() {
        let (a, b) = tuckedPair(in: registry)
        a.tucked = false
        registry.rehost(b, over: a)
        XCTAssertFalse(a.tucked, "rehost leaves the browser flags to bring")
        XCTAssertTrue(b.tucked)
    }

    func testHoldGivesTheSceneAnotherBrowserAndBack() {
        let scene = registry.scene.browser
        let other = registry.makeWindow(record: WindowRecord())
        registry.scene.hold(other)
        XCTAssertTrue(registry.scene.browser === other && other.inScene && !scene.inScene)
        registry.scene.hold(scene)
        XCTAssertTrue(registry.scene.browser === scene && scene.inScene && !other.inScene)
    }

    /// Through SwiftUI's window, both ways: the scene's browser leaving it
    /// (it is `current`), then coming back (it is `next`). The scene's own
    /// view is SwiftUI's and stays; the slot changes instead.
    func testRehostTradesTheSceneWindowBothWays() throws {
        let scene = registry.scene.browser
        let sceneWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
                                   styleMask: [.titled], backing: .buffered, defer: true)
        sceneWindow.isReleasedWhenClosed = false
        scene.window = sceneWindow
        defer { scene.window = nil }
        let (_, b) = tuckedPair(in: registry)
        let wb = try XCTUnwrap(b.window)
        let sceneView = sceneWindow.contentView

        trade(b, over: scene)
        XCTAssertTrue(registry.scene.browser === b && b.inScene && !scene.inScene)
        XCTAssertTrue(b.window === sceneWindow && scene.window === wb)
        XCTAssertTrue(sceneWindow.contentView === sceneView, "SwiftUI's window keeps its own view")
        XCTAssertTrue(registry.slot(of: sceneWindow) === registry.scene)
        XCTAssertEqual(drawn(sceneWindow), [b])
        XCTAssertEqual(drawn(wb), [scene], "the scene's browser in b's window")

        trade(scene, over: b)
        XCTAssertTrue(registry.scene.browser === scene && scene.inScene && !b.inScene)
        XCTAssertTrue(scene.window === sceneWindow && b.window === wb)
        XCTAssertTrue(sceneWindow.contentView === sceneView)
        XCTAssertEqual(drawn(sceneWindow), [scene])
        XCTAssertEqual(drawn(wb), [b], "b back in its window")
    }

    func testOnlyTheVisibleSlotCanRevealButEitherCanFinish() throws {
        let (a, b) = tuckedPair(in: registry)
        let front = try XCTUnwrap(a.window.flatMap(registry.slot(of:)))
        let behind = try XCTUnwrap(b.window.flatMap(registry.slot(of:)))
        let view = try XCTUnwrap(front.shown.first)
        a.spaceSwipe = -120
        b.spaceSwipe = 40
        defer { b.spaceSwipe = 0 }
        registry.rehost(b, over: a)
        XCTAssertTrue(front.revealing)
        XCTAssertFalse(behind.revealing)
        behind.revealComing()
        XCTAssertFalse(view.isHidden)
        XCTAssertEqual(a.spaceSwipe, -120)
        behind.endMove()
        XCTAssertEqual(a.spaceSwipe, 0)
        XCTAssertFalse(front.revealing)
        XCTAssertTrue(view.superview === behind)
        front.endMove()
        XCTAssertTrue(view.superview === behind)
    }
}
