import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Search

/// ⌘-click on a page in History opens it in a tab behind the one listing it,
/// as Chrome's history does, and leaves the list open for the page after;
/// a plain click still goes to it in the tab the list is on. The clicks go
/// through NSApp, as a hand's do, so the ⌘ they carry is the one the row
/// reads (TabClicks.flags), and hosted as OptionClickTests hosts the column.
@MainActor
final class HistoryClickTests: WindowTestCase {
    override var testWindowInput: WindowInput? { .application(NotificationCenter()) }
    private var profiles: [Profile] = []
    private var browsers: [Browser] = []
    private var windows: [NSWindow] = []
    private var activationPolicy: NSApplication.ActivationPolicy?

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func tearDown() async throws {
        for window in windows { window.contentView = nil; window.close() }
        for browser in browsers {
            browser.window = nil
            browser.cancelTabEdit()
            browser.closeAll()
        }
        for profile in profiles { existingTestWindows?.directory.profiles.delete(profile.id) }
        if let activationPolicy { NSApp.setActivationPolicy(activationPolicy) }
        windows.removeAll()
        browsers.removeAll()
        try await super.tearDown()
    }

    func testCommandClickOpensThePageInATabBehind() async throws {
        let (browser, first) = try await listed()
        let window = try await panel(browser)
        let before = browser.tabs.count

        let opened = try await clickRow(in: window, browser: browser, command: true)
        XCTAssertEqual(browser.tabs.count, before + 1, "a tab of its own")
        XCTAssertEqual(opened.address, first, "the page the row names")
        XCTAssertNotEqual(browser.active?.id, opened.id, "behind the list, not over it")
        XCTAssertEqual(browser.active?.page?.kind, .history, "History is still the page on screen")
    }

    func testShiftCommandClickOpensThePageInATabInFront() async throws {
        let (browser, first) = try await listed()
        let window = try await panel(browser)
        let before = browser.tabs.count

        let opened = try await clickRow(in: window, browser: browser, command: true, shift: true)
        XCTAssertEqual(browser.tabs.count, before + 1, "a tab of its own")
        XCTAssertEqual(opened.address, first, "the page the row names")
        XCTAssertEqual(browser.active?.id, opened.id, "in front, as a link's ⇧⌘-click is")
    }

    func testPlainClickGoesToThePageItIsListedOn() async throws {
        let (browser, first) = try await listed()
        let window = try await panel(browser)
        let before = browser.tabs.count

        _ = try await clickRow(in: window, browser: browser, command: false)
        XCTAssertEqual(browser.tabs.count, before, "no tab added")
        XCTAssertEqual(browser.active?.address, first, "the page, in the tab that listed it")
        XCTAssertNil(browser.pageTab(.history), "the list gave way to the page")
    }

    /// The check, where the site's mark is, picks the row and opens nothing;
    /// Delete then removes it, and only it.
    func testTheCheckPicksARowAndDeleteRemovesIt() async throws {
        let (browser, first) = try await listed()
        let picks = HistoryPick()
        let window = try await panel(browser, picks: picks)
        browser.window = window
        window.contentView?.layoutSubtreeIfNeeded()
        let list = try XCTUnwrap(listBounds(in: window), "the list of pages")
        // The first row, found from its top: a click on the day's name does
        // nothing, and the click after the row's would be the second row's.
        for y in stride(from: list.maxY - 10, through: list.minY + 10, by: -8) {
            try await click(NSPoint(x: list.minX + 24, y: y), in: window, command: false)
            if !picks.selection.keys.isEmpty { break }
        }
        XCTAssertFalse(picks.selection.keys.isEmpty, "a row is picked")
        XCTAssertEqual(browser.active?.page?.kind, .history, "nothing opened")
        // A second list must not take the first list's modifier state,
        // selection or Delete command. Send the key through AppKit.
        let (second, _) = try await listed()
        second.window = try await panel(second)
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(100))
        let event = try key(in: window, code: 51, characters: "\u{7f}")
        NSApp.sendEvent(event)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(second.history.everything().count, 2, "the other list is untouched")
        XCTAssertEqual(browser.history.everything().count, 1, "one page gone")
        XCTAssertNotEqual(browser.history.everything().first?.url, first, "the one picked")
    }

    func testHistoryListensOnlyWhileItsPanelsAreMounted() {
        let events = PassthroughSubject<WindowInput.Event, Never>()
        var installed = 0, removed = 0
        let stream = events.handleEvents(receiveSubscription: { _ in installed += 1 },
                                         receiveCancel: { removed += 1 })
        let windows = isolatedWindows(input: .events(stream.eraseToAnyPublisher()))
        let keys = windows.keyPresses
        XCTAssertEqual(installed, 0)
        let first = keys.sink { _ in }
        let second = keys.sink { _ in }
        XCTAssertEqual(installed, 1)
        first.cancel()
        XCTAssertEqual(removed, 0)
        second.cancel()
        XCTAssertEqual(removed, 1)
        let again = keys.sink { _ in }
        XCTAssertEqual(installed, 2)
        again.cancel()
        XCTAssertEqual(removed, 2)
    }

    func testAListOnlyClaimsItsOwnSelectionKeysOutsideTheSearchField() throws {
        _ = NSApplication.shared
        let first = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        let second = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        for window in [first, second] {
            window.isReleasedWhenClosed = false
            windows.append(window)
        }
        let picks = HistoryPick()
        let all = WindowInput.Event(try key(in: first, code: 0, characters: "a", flags: .command))
        let escape = WindowInput.Event(try key(in: first, code: 53, characters: "\u{1b}"))
        let forward = WindowInput.Event(try key(in: first, code: 117, characters: "\u{f728}"))
        XCTAssertNil(picks.command(all, in: second, searchFocused: false))
        XCTAssertNil(picks.command(all, in: first, searchFocused: true))
        XCTAssertEqual(picks.command(all, in: first, searchFocused: false), .selectAll)
        XCTAssertNil(picks.command(escape, in: first, searchFocused: false))
        XCTAssertNil(picks.command(forward, in: first, searchFocused: false))
        picks.selection.selectAll(["one", "two"])
        XCTAssertEqual(picks.command(escape, in: first, searchFocused: false), .cancel)
        XCTAssertEqual(picks.command(forward, in: first, searchFocused: false), .remove)
        forward.consume()
        XCTAssertNil(picks.command(forward, in: first, searchFocused: false))
        let editor = NSTextView()
        first.contentView = editor
        XCTAssertTrue(first.makeFirstResponder(editor))
        XCTAssertNil(picks.command(escape, in: first, searchFocused: false))
    }

    private func key(in window: NSWindow, code: UInt16, characters: String,
                     flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                       isARepeat: false, keyCode: code))
    }

    // MARK: - the panel under the hand

    /// A browser with History open on it, and two pages listed today.
    private func listed() async throws -> (Browser, URL) {
        _ = NSApplication.shared
        if activationPolicy == nil { activationPolicy = NSApp.activationPolicy() }
        NSApp.setActivationPolicy(.prohibited)
        // Other windows in this test process can still record visits.
        let profile = testWindows.directory.profiles.add(named: "History clicks")
        profiles.append(profile)
        let browser = testWindows.makeWindow(record: WindowRecord(space: profile.home))
        browsers.append(browser)
        browser.recalling = true
        browser.select(try XCTUnwrap(browser.pageTab(.history), "History, in a tab"))
        let first = URL(string: "https://example.invalid/alpha")!
        let second = URL(string: "https://example.invalid/beta")!
        browser.history.take(first, title: "Alpha", count: 1, last: Date())
        browser.history.take(second, title: "Beta", count: 1, last: Date().addingTimeInterval(-60))
        // The file is read off the main thread, and a page taken while it
        // loads is kept until it has been: the panel's onAppear must find
        // them there, or it opens on a list with no rows.
        for _ in 0..<100 {
            if browser.history.everything().count == 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(browser.history.everything().count, 2, "both pages are listed")
        return (browser, first)
    }

    private func panel(_ browser: Browser, picks: HistoryPick? = nil) async throws -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Flexible, so the hosting view fills the window: the card keeps its
        // own height, its list the 420 points it asks for.
        let host = NSHostingView(rootView: HistoryPanel(browser: browser, picks: picks ?? HistoryPick())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 700)
        window.contentView = host
        window.orderFrontRegardless()
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(window.frame) }, "never on a screen")
        windows.append(window)
        // The panel prepares its rows asynchronously. Wait for the real
        // scroll view before locating the row, as a click needs its frame.
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if listBounds(in: window) != nil { return window }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("History did not present the list")
        throw CocoaError(.fileNoSuchFile)
    }

    /// Clicks down the list, top to bottom, until a row answers: the first
    /// is the page last seen, which is the one the assertions expect.
    @discardableResult
    private func clickRow(in window: NSWindow, browser: Browser, command: Bool, shift: Bool = false) async throws -> (id: UUID, address: URL?) {
        let before = browser.tabs.count
        let first = try XCTUnwrap(browser.history.everything().first?.url)
        // Inside the list, never the field above it, whose press waits for
        // the up in a tracking loop of its own.
        window.contentView?.layoutSubtreeIfNeeded()
        let list = try XCTUnwrap(listBounds(in: window), "the list of pages")
        for y in stride(from: list.maxY - 10, through: list.minY + 10, by: -8) {
            try await click(NSPoint(x: list.midX, y: y), in: window, command: command, shift: shift)
            if command, browser.tabs.count == before + 1 {
                let tab = try XCTUnwrap(browser.tabs.last { tab in tab.address == first }, "the row's page")
                return (tab.id, tab.address)
            }
            if !command, let active = browser.active, active.address == first { return (active.id, active.address) }
        }
        XCTFail("no history row was under the clicks")
        throw CocoaError(.fileNoSuchFile)
    }

    /// The tall scrolling list of pages, in the window's coordinates: the
    /// field's own scroll view, a line high, is not it.
    private func listBounds(in window: NSWindow) -> NSRect? {
        func all(_ view: NSView, _ into: inout [NSScrollView]) {
            if let scroll = view as? NSScrollView { into.append(scroll) }
            for sub in view.subviews { all(sub, &into) }
        }
        guard let host = window.contentView else { return nil }
        var scrolls: [NSScrollView] = []
        all(host, &scrolls)
        return scrolls
            .map { $0.convert($0.bounds, to: nil) }
            .filter { $0.height > 200 }
            .max { $0.height < $1.height }
    }

    /// Down and up, through NSApp as the hand's are, with ⌘ (and ⇧) on both or not.
    private func click(_ point: NSPoint, in window: NSWindow, command: Bool, shift: Bool = false) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: NSEvent.ModifierFlags(command ? [.command] : []).union(shift ? [.shift] : []),
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1
            ))
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(40))
        }
        try await Task.sleep(for: .milliseconds(120))
    }
}
