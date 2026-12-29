import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class WindowCommandsTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() { _ = NSApplication.shared }

    private func key(_ window: NSWindow?) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
    }

    func testOneMonitorRoutesToTheMountedWindowAndHandlesPopupsOnce() throws {
        var installs = 0, stops = 0
        let events = PassthroughSubject<WindowInput.Event, Never>()
        let input = WindowInput.events(events.handleEvents(receiveSubscription: { _ in installs += 1 },
                                                           receiveCancel: { stops += 1 }).eraseToAnyPublisher())
        var app = AppDependencies.live
        app.launch = .init()
        let windows = Browsers.isolated(input: input, application: app)
        let main = windows.makeWindow(record: WindowRecord())
        let other = windows.makeWindow(record: WindowRecord())
        let popup = windows.makeWindow(record: WindowRecord(), websitePopup: true)
        let views = [main, other, popup].map { browser in
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 410),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            browser.window = window
            windows.register(browser)
            return window
        }
        defer {
            for browser in windows.all.reversed() { windows.discard(browser) }
            for view in views { view.close() }
        }

        let commands = windows.commands
        let first = WindowMount(), second = WindowMount()
        first.window = views[0]
        second.window = views[1]
        commands.watch(main, in: first)
        commands.watch(other, in: WindowMount())
        commands.watch(other, in: second)
        XCTAssertEqual(installs, 1)
        XCTAssertTrue(try commands.target(for: key(views[0]))?.browser === main)
        XCTAssertTrue(try commands.target(for: key(views[1]))?.browser === other)

        let press = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: 30, y: 10), modifierFlags: [], timestamp: 0,
            windowNumber: views[1].windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let click = WindowInput.Event(press)
        events.send(click)
        XCTAssertFalse(click.consumed)
        XCTAssertEqual(other.transfers.lastPress?.at.x, 30)
        XCTAssertNil(main.transfers.lastPress)

        second.window = nil
        XCTAssertNil(try commands.target(for: key(views[1])))
        second.window = views[1]
        windows.becameKey(popup)
        XCTAssertTrue(try commands.target(for: key(views[2]))?.browser === main)
        commands.forget(main)
        XCTAssertNil(commands.keys(for: main))
        XCTAssertEqual(stops, 0)
        XCTAssertTrue(try commands.target(for: key(views[2]))?.browser === other)
        commands.forget(other)
        commands.forget(other)
        XCTAssertEqual(stops, 1)
    }

    func testWebKitReturningAKeyCannotConsumeAnotherRegistrysFirstAttempt() throws {
        let left = isolatedWindows(), right = isolatedWindows()
        let event = try key(nil)
        XCTAssertTrue(left.commands.offerToPage(event))
        XCTAssertTrue(right.commands.offerToPage(event))
        XCTAssertFalse(right.commands.offerToPage(event))
        XCTAssertFalse(left.commands.offerToPage(event))
    }
}
