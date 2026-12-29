import AppKit
import Carbon
import XCTest
@testable import Search

/// A small window's page commands are its page's (#2548). Left to the menus,
/// they acted on the browser window's tab behind it: ⇧⌘W closed that window
/// with all its tabs, ⌘P printed its page, ⇧⌘V loaded the clipboard there.
@MainActor
final class LittleWindowCommandsTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
    }

    private func little(over browser: Browser, at address: String) throws -> (LittleWindow, Tab) {
        let tab = Tab(services: testWindows.pageServices)
        tab.restore(url: URL(string: address)!, title: "Aside")
        testWindows.littleWindows.show(tab, for: browser, front: false)
        return (try XCTUnwrap(testWindows.littleWindows.holding(tab.id)), tab)
    }

    private func press(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags, in little: LittleWindow) -> Bool {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: little.windowNumber,
            context: nil, characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: Self.keyCode(typing: chars, or: code))!
        return little.take(event)
    }

    /// The key that types `letter` in the layout in use, as shortcuts read
    /// it: on an AZERTY Mac code 13 is z and 46 is a comma, not w and m.
    private static func keyCode(typing letter: String, or qwerty: UInt16) -> UInt16 {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layout = KeyLayout.Layout(source) else { return qwerty }
        return (0..<128).map(UInt16.init).first { layout.type($0, modifiers: 0) == letter.lowercased() } ?? qwerty
    }

    func testSmallWindowAndBrowserShareOnlyTheirApplicationsClipboard() throws {
        let other = isolatedWindows()
        let browser = testWindows.makeWindow(record: WindowRecord())
        let (little, tab) = try little(over: browser, at: "https://example.test/aside?utm_source=feed")
        defer { little.close(); browser.closeAll() }
        let here = testWindows.pageServices.clipboard.board
        let there = other.pageServices.clipboard.board
        XCTAssertNotEqual(here.name, .general)
        XCTAssertNotEqual(there.name, .general)
        XCTAssertNotEqual(here.name, there.name)
        there.setString("untouched", forType: .string)

        XCTAssertTrue(press("c", 8, [.command, .shift, .option], in: little))
        XCTAssertEqual(here.string(forType: .string), "https://example.test/aside")
        browser.copyAddress(of: tab)
        XCTAssertEqual(here.string(forType: .string), "https://example.test/aside?utm_source=feed")
        XCTAssertEqual(there.string(forType: .string), "untouched")
    }

    private final class Field: NSTextView {
        private(set) var pastes = 0
        override func pasteAsPlainText(_ sender: Any?) { pastes += 1 }
    }

    func testPasteAndGoLeavesPlainTextPastingToTheActiveEditor() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        let (little, tab) = try little(over: browser, at: "https://example.test/aside")
        defer { little.close(); browser.closeAll() }
        let window = try XCTUnwrap(little.contentView?.window)
        let field = Field(frame: NSRect(x: 0, y: 0, width: 120, height: 30))
        window.contentView?.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertTrue(press("v", 9, [.command, .shift], in: little))
        XCTAssertEqual(field.pastes, 1)
        XCTAssertEqual(tab.address?.absoluteString, "https://example.test/aside")
    }

    func testEachPageCommandHasAKeyTheSmallWindowTakes() throws {
        for id in LittleWindow.pageCommands {
            XCTAssertTrue(Command.all.contains { $0.id == id }, "\(id) is a command Settings › Shortcuts knows")
        }
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let (little, _) = try little(over: browser, at: "https://example.com/aside")
        defer { little.close() }
        // Not ⇧⌘W: it closes the window (see below). ⌘P is said, on a test run.
        let pressed: [(String, UInt16, NSEvent.ModifierFlags, String)] = [
            ("p", 35, [.command], "⌘P"),
            ("f", 3, [.command], "⌘F"),
            ("d", 2, [.command], "⌘D"),
            ("p", 35, [.command, .shift], "⇧⌘P"),
            ("m", 46, [.command, .shift], "⇧⌘M"),
        ]
        for (chars, code, flags, name) in pressed {
            XCTAssertTrue(press(chars, code, flags, in: little), "\(name) is the small window's, never the menus'")
        }
    }

    func testOpenInAnotherSpaceShortcutUsesTheChevronsMenu() throws {
        let saved = testWindows.directory.allSpaces()
        let wasOn = testWindows.preferences.usesSpaces
        defer {
            testWindows.directory.replace(saved)
            testWindows.preferences.usesSpaces = wasOn
        }
        testWindows.directory.replace(saved + [Space(id: UUID(), name: "Work", colour: 0)])
        testWindows.preferences.usesSpaces = true
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let (little, tab) = try little(over: browser, at: "https://example.com/aside")
        defer { little.close() }

        XCTAssertTrue(press("O", 31, [.command, .shift], in: little))
        XCTAssertTrue(little.spaces.open)
        XCTAssertTrue(press("\u{f701}", 125, [], in: little))
        XCTAssertNotNil(little.spaces.marked)
        XCTAssertTrue(press("O", 31, [.command, .shift], in: little))
        XCTAssertFalse(little.spaces.open)
        XCTAssertNil(little.spaces.marked)
        XCTAssertTrue(testWindows.littleWindows.holding(tab.id) === little)

        XCTAssertTrue(press("O", 31, [.command, .shift], in: little))
        XCTAssertTrue(press("\u{1b}", 53, [], in: little))
        XCTAssertFalse(little.spaces.open)
        XCTAssertTrue(testWindows.littleWindows.holding(tab.id) === little)

        testWindows.preferences.usesSpaces = false
        XCTAssertFalse(press("O", 31, [.command, .shift], in: little))
        XCTAssertFalse(little.spaces.open)

        testWindows.preferences.usesSpaces = true
        let keys = testWindows.shortcuts
        keys.assign(KeyCombo("o", shift: true), to: "file.newTab")
        defer { keys.reset("file.newTab") }
        XCTAssertFalse(press("O", 31, [.command, .shift], in: little))
        XCTAssertFalse(little.spaces.open)
    }

    func testCloseWindowClosesTheSmallWindowNotTheBrowsers() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        browser.tabs.first?.restore(url: URL(string: "https://example.com/behind")!, title: "Behind")
        let before = browser.tabs.map(\.id)
        let (little, tab) = try little(over: browser, at: "https://example.com/aside")

        XCTAssertTrue(press("w", 13, [.command, .shift], in: little))

        XCTAssertNil(testWindows.littleWindows.holding(tab.id), "⇧⌘W closes the small window")
        XCTAssertEqual(browser.tabs.map(\.id), before, "and leaves the browser window's tabs be")
    }

    func testPrintIsTheSmallWindowsPage() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let (little, tab) = try little(over: browser, at: "https://example.com/printed")
        defer { little.close() }

        little.run("file.print")

        XCTAssertEqual(testWindows.littleWindows.printed, tab.id)
    }

    func testAddThisPageKeepsTheSmallWindowsPageWithoutACard() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let address = URL(string: "https://example.com/kept-from-a-small-window")!
        let (little, tab) = try little(over: browser, at: address.absoluteString)
        defer {
            little.close()
            if let mark = browser.bookmarks.bookmark(for: address) { browser.bookmarks.remove(mark.id) }
        }

        XCTAssertEqual(browser.bookmarkWithoutCard(tab), "Bookmarked")
        XCTAssertNotNil(browser.bookmarks.bookmark(for: address))
        XCTAssertEqual(browser.bookmarkWithoutCard(tab), "Already a bookmark")
        XCTAssertNil(browser.bookmarkCard, "no card opens in the browser window behind")
    }
}
