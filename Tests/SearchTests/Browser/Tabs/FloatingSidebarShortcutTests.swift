import AppKit
import SwiftUI
import XCTest
@testable import Search

@MainActor
final class FloatingSidebarShortcutTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testAssignedShortcutFloatsAndDismissesOnlyTheHiddenSidebar() async throws {
        _ = NSApplication.shared
        let store = testWindows.shortcuts
        store.resetAll()
        let prefs = testWindows.preferences
        let layout = (prefs.sidebar, prefs.sidePosition, prefs.sideIcons)
        let reduced = testWindows.preferences.motion.testReduceMotion
        prefs.tabsLayout = .left
        testWindows.preferences.motion.testReduceMotion = false
        let browser = testWindows.makeWindow(record: WindowRecord())
        try XCTUnwrap(browser.active).show(InternalPage(.history))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(browser: browser))
        window.orderBack(nil)
        defer {
            store.resetAll()
            browser.windows.commands.forget(browser)
            window.contentView = nil
            window.close()
            browser.closeAll()
            (prefs.sidebar, prefs.sidePosition, prefs.sideIcons) = layout
            testWindows.preferences.motion.testReduceMotion = reduced
        }

        for _ in 0..<50 where browser.windows.commands.keys(for: browser)?.shortcut == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let take = try XCTUnwrap(browser.windows.commands.keys(for: browser)?.shortcut)
        func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = [],
                 repeating: Bool = false) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeating, keyCode: code))
        }
        let flags: NSEvent.ModifierFlags = [.command, .control]
        let shortcut = try key(5, "g", flags: flags)
        let repeated = try key(5, "g", flags: flags, repeating: true)
        let escape = try key(53, "\u{1B}")

        browser.folded = true
        let command = try XCTUnwrap(Command.all.first { $0.id == Command.floatingSidebar })
        XCTAssertNil(command.defaultKey)
        XCTAssertNil(store.key(for: command.id))
        XCTAssertTrue(take(shortcut) === shortcut)

        store.assign(try XCTUnwrap(KeyCombo(event: shortcut)), to: command.id)
        XCTAssertNil(take(shortcut))
        XCTAssertTrue(browser.columnMotion.held)
        XCTAssertTrue(browser.peeking)
        XCTAssertTrue(browser.folded)
        XCTAssertNil(take(repeated))
        XCTAssertTrue(browser.peeking)

        XCTAssertNil(take(shortcut))
        XCTAssertFalse(browser.peeking)
        XCTAssertTrue(browser.folded)

        XCTAssertNil(take(shortcut))
        XCTAssertNil(take(escape))
        XCTAssertFalse(browser.columnMotion.held)
        XCTAssertFalse(browser.peeking)
        XCTAssertTrue(browser.folded)

        browser.peek(true)
        XCTAssertNil(take(shortcut))
        XCTAssertTrue(browser.columnMotion.held)
        browser.toggleFold()
        XCTAssertFalse(browser.columnMotion.held)
        XCTAssertFalse(browser.peeking)
        XCTAssertFalse(browser.folded)
        XCTAssertTrue(take(shortcut) === shortcut)

        prefs.tabsLayout = .top
        browser.folded = true
        XCTAssertTrue(take(shortcut) === shortcut)
        XCTAssertFalse(browser.peeking)
    }

    func testClosingDuringAReducedMotionRevealKeepsTheSidebarHidden() async {
        _ = NSApplication.shared
        let prefs = testWindows.preferences
        let layout = (prefs.sidebar, prefs.sidePosition, prefs.sideIcons)
        let motion = (testWindows.preferences.motion.instant, testWindows.preferences.motion.testReduceMotion)
        let slides = testWindows.preferences.store.object(forKey: Motion.slidesKey)
        prefs.tabsLayout = .left
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer {
            browser.closeAll()
            (prefs.sidebar, prefs.sidePosition, prefs.sideIcons) = layout
            (testWindows.preferences.motion.instant, testWindows.preferences.motion.testReduceMotion) = motion
            testWindows.preferences.store.set(slides, forKey: Motion.slidesKey)
        }
        testWindows.preferences.motion.instant = false
        testWindows.preferences.motion.testReduceMotion = true
        testWindows.preferences.store.set(true, forKey: Motion.slidesKey)
        browser.folded = true

        browser.toggleFloatingSidebar()
        XCTAssertTrue(browser.columnMotion.held)
        XCTAssertTrue(browser.dismissFloatingSidebar())
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { finished.resume() }
        }

        XCTAssertFalse(browser.columnMotion.held)
        XCTAssertFalse(browser.peeking)
        XCTAssertTrue(browser.folded)
    }
}
