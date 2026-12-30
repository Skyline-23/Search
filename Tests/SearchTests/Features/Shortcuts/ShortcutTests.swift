import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Search

@MainActor
final class ShortcutTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        testWindows.preferences.store.removeObject(forKey: "shortcuts")
        testWindows.preferences.store.removeObject(forKey: "links.peekClick")
    }

    override func tearDown() async throws {
        existingTestWindows?.preferences.store.removeObject(forKey: "shortcuts")
        existingTestWindows?.preferences.store.removeObject(forKey: "links.peekClick")
    }

    func testCommandSpaceCanBeAssignedToNewTabAndReloaded() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        let combo = try XCTUnwrap(KeyCombo(event: event))
        XCTAssertEqual(combo, KeyCombo("space"))
        XCTAssertTrue(combo.isUsable)
        XCTAssertFalse(testWindows.shortcuts.rules.isReserved(combo))

        let store = ShortcutStore(settings: testWindows.preferences.store)
        XCTAssertEqual(store.key(for: "file.newTab"), KeyCombo("t"))
        store.assign(combo, to: "file.newTab")
        let reloaded = ShortcutStore(settings: testWindows.preferences.store)
        XCTAssertEqual(reloaded.key(for: "file.newTab"), combo)
        XCTAssertEqual(reloaded.customCommand(on: combo)?.id, "file.newTab")
        XCTAssertTrue(reloaded.isFreed(KeyCombo("t")))
        reloaded.reset("file.newTab")
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).key(for: "file.newTab"), KeyCombo("t"))
        XCTAssertNil(reloaded.customCommand(on: combo))

        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("space", option: true)))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("space", command: false, control: true)))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("space", command: false, option: true, control: true)))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("q")))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("c")))
    }

    func testCommandSpaceRunsNewTabThroughTheKeyHandler() async throws {
        _ = NSApplication.shared
        testWindows.shortcuts.resetAll()
        let prefs = testWindows.preferences
        let before = (prefs.floatingNewTab, prefs.newTabsArePrivate, prefs.newTabEveryTime)
        prefs.floatingNewTab = false
        prefs.newTabsArePrivate = false
        prefs.newTabEveryTime = true
        let browser = testWindows.makeWindow(record: WindowRecord())
        browser.welcoming = false
        browser.newsShowing = false
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(browser: browser))
        window.orderBack(nil)
        defer {
            testWindows.shortcuts.resetAll()
            browser.windows.commands.forget(browser)
            window.contentView = nil
            window.close()
            browser.closeAll()
            (prefs.floatingNewTab, prefs.newTabsArePrivate, prefs.newTabEveryTime) = before
        }
        for _ in 0..<50 where browser.windows.commands.keys(for: browser)?.shortcut == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let take = try XCTUnwrap(browser.windows.commands.keys(for: browser)?.shortcut)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        let count = browser.tabs.count
        XCTAssertTrue(take(event) === event, "unassigned ⌘Space is left alone")
        XCTAssertEqual(browser.tabs.count, count)

        testWindows.shortcuts.assign(KeyCombo("space"), to: "file.newTab")
        XCTAssertNil(take(event))
        XCTAssertEqual(browser.tabs.count, count + 1)
        XCTAssertEqual(browser.active?.isBlank, true)
    }

    func testSingleKeyNavigationIsOptionalAndPersists() {
        let id = "keys.singleNavigation"
        let saved = testWindows.preferences.store.object(forKey: id)
        defer { testWindows.preferences.store.set(saved, forKey: id) }
        testWindows.preferences.store.removeObject(forKey: id)
        let prefs = reloadedPreferences()
        XCTAssertFalse(prefs.singleKeyNavigation)
        XCTAssertTrue(SettingsIndex.find("single key").contains { $0.id == id && $0.page == .keyboard })
        XCTAssertTrue(SettingsIndex.apply(id, true, to: prefs))
        XCTAssertTrue(reloadedPreferences().singleKeyNavigation)
        XCTAssertTrue(SettingsIndex.apply(id, false, to: prefs))
        XCTAssertFalse(reloadedPreferences().singleKeyNavigation)
    }

    func testSingleKeySettingsListFollowsTheSwitchAndMatchesActionsAndAliases() {
        let browser = testWindows.makeWindow(record: WindowRecord())
        let prefs = browser.prefs
        let before = (prefs.singleKeyNavigation, prefs.splitView)
        defer {
            (prefs.singleKeyNavigation, prefs.splitView) = before
            browser.closeAll()
        }
        let page = ShortcutsPage(browser: browser, store: testWindows.shortcuts, prefs: prefs)
        prefs.splitView = true
        prefs.singleKeyNavigation = false
        XCTAssertTrue(page.singleKeys(matching: "").isEmpty)

        prefs.singleKeyNavigation = true
        XCTAssertEqual(page.singleKeys(matching: "").map(\.keys), [["J"], ["K"], ["D"], ["V"], ["/", "Space"]])
        XCTAssertEqual(page.singleKeys(matching: " split ").map(\.keys), [["V"]])
        XCTAssertEqual(page.singleKeys(matching: "new tab").map(\.keys), [["/", "Space"]])
        XCTAssertTrue(page.singleKeys(matching: "unassigned command").isEmpty)

        prefs.splitView = false
        XCTAssertEqual(page.singleKeys(matching: "").map(\.keys), [["J"], ["K"], ["D"], ["/", "Space"]])
        prefs.singleKeyNavigation = false
        XCTAssertTrue(page.singleKeys(matching: "split").isEmpty)
    }

    func testResolvedActionUsesTheReceivingWindowEachTime() throws {
        let first = isolatedWindows()
        let second = isolatedWindows()
        let a = first.makeWindow(record: WindowRecord())
        let b = second.makeWindow(record: WindowRecord())
        defer { a.closeAll(); b.closeAll() }
        let action = try XCTUnwrap(Command.named("bookmarks.bar"))
        a.prefs.bookmarksBar = false
        b.prefs.bookmarksBar = false
        action.run(a)
        XCTAssertTrue(a.prefs.bookmarksBar)
        XCTAssertFalse(b.prefs.bookmarksBar)
        action.run(b)
        XCTAssertTrue(a.prefs.bookmarksBar)
        XCTAssertTrue(b.prefs.bookmarksBar)
    }

    func testSingleKeysAndMenusResolveToTheSameWindowActions() throws {
        let ids = ["tabs.next", "tabs.previous", "file.closeTab", "tabs.split", "file.newTab"]
        let actions = try ids.map { try XCTUnwrap(Command.named($0)).action }
        XCTAssertEqual(ModernKeys.bindings.map(\.action), actions)
        XCTAssertEqual(Command.named("spaces.1")?.action, .space(1))
        XCTAssertEqual(Command.named("spaces.9")?.action, .space(9))
        XCTAssertEqual(Command.named("profiles.1")?.action, .profile(1))
        XCTAssertEqual(Command.named("profiles.9")?.action, .profile(9))
    }

    func testSplitViewSingleKeyRequiresPlainV() throws {
        let browser = testWindows.makeWindow(record: WindowRecord())
        let before = browser.prefs.splitView
        defer {
            browser.prefs.splitView = before
            browser.closeAll()
        }
        func event(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "v",
                charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
        }
        browser.prefs.splitView = true
        XCTAssertEqual(ModernKeys.binding(for: try event([]), in: browser)?.keys, ["V"])
        for flags: NSEvent.ModifierFlags in [.command, .option, .control, .shift, .capsLock] {
            XCTAssertNil(ModernKeys.binding(for: try event(flags), in: browser), "modifier flags: \(flags.rawValue)")
        }
        browser.prefs.splitView = false
        XCTAssertNil(ModernKeys.binding(for: try event([]), in: browser))
    }

    func testSingleKeyNavigationYieldsToPageHandlersAndFocusedControls() async throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        registerForTest(browser)
        browser.welcoming = false
        browser.newsShowing = false
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        try """
            <title>Key test</title><select id="box"><option>Friday</option></select>
            """.write(to: fixture, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let tab = browser.open(fixture, foreground: true)
        let web = tab.web
        let before = browser.prefs.singleKeyNavigation
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = try XCTUnwrap(window.contentView)
        let hosting = NSHostingView(rootView: ContentView(browser: browser))
        hosting.frame = root.bounds
        root.addSubview(hosting)
        window.orderBack(nil)
        defer {
            browser.prefs.singleKeyNavigation = before
            browser.windows.commands.forget(browser)
            window.contentView = nil
            window.close()
            browser.closeAll()
        }
        for _ in 0..<100 where browser.windows.commands.keys(for: browser)?.shortcut == nil || web.title != "Key test" || web.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        let take = try XCTUnwrap(browser.windows.commands.keys(for: browser)?.shortcut)
        func closeKey(_ flags: NSEvent.ModifierFlags = [], repeat held: Bool = false) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: held, keyCode: 2))
        }
        XCTAssertTrue(window.makeFirstResponder(web))
        browser.prefs.singleKeyNavigation = false
        XCTAssertNotNil(take(try closeKey()))
        browser.prefs.singleKeyNavigation = true
        XCTAssertNotNil(take(try closeKey(.shift)))
        XCTAssertNotNil(take(try closeKey(.option)))
        browser.snapping = true
        XCTAssertNil(ModernKeys.browser(for: web))
        browser.snapping = false

        let text = NSTextView()
        window.contentView?.addSubview(text)
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertNil(ModernKeys.browser(for: web))
        XCTAssertTrue(window.makeFirstResponder(web))

        // A page's own key handler (even added dynamically on window in bubble phase)
        // runs first and keeps the key when it calls preventDefault().
        _ = try await web.evaluateJavaScript("""
            window.seen = [];
            window.claim = true;
            window.addEventListener('keydown', e => {
              window.seen.push(e.key);
              if (window.claim && e.key === 'd') e.preventDefault();
              if (e.key === 'g') document.getElementById('box').focus();
            }, false); true
            """)
        web.keyDown(with: try closeKey())
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("window.seen.includes('d')") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(browser.active === tab, "page preventDefault() must keep the tab open")

        // The preceding key moves focus into a form control inside WebKit.
        _ = try await web.evaluateJavaScript("window.seen = []; window.claim = false; true")
        let focus = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "g", charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5))
        web.keyDown(with: focus)
        web.keyDown(with: try closeKey())
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("window.seen.includes('d')") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let fieldKeys = try await web.evaluateJavaScript("window.seen") as? [String]
        XCTAssertEqual(fieldKeys, ["g", "d"])
        XCTAssertTrue(browser.active === tab)

        // Blurring the control lets an unhandled fresh D close the tab, while repeat does not.
        _ = try await web.evaluateJavaScript("document.getElementById('box').blur(); true")
        web.keyDown(with: try closeKey(repeat: true))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(browser.active === tab)
        web.keyDown(with: try closeKey())
        for _ in 0..<100 where browser.active === tab { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(browser.tabs.contains { $0 === tab })
    }

    /// A button's tooltip says its command's key as it stands (shortcutHelp):
    /// the default, then the one you gave it, then none once it's cleared.
    func testTooltipsFollowTheKeys() {
        let store = ShortcutStore(settings: testWindows.preferences.store)
        XCTAssertEqual(store.tip("Downloads", "history.downloads"), "Downloads   ⇧⌘J")
        XCTAssertEqual(store.tip("Back", "tabs.back"), "Back   ⌘[")
        store.assign(KeyCombo("d", option: true), to: "history.downloads")
        XCTAssertEqual(store.tip("Downloads", "history.downloads"), "Downloads   ⌥⌘D")
        store.clear("history.downloads")
        XCTAssertEqual(store.tip("Downloads", "history.downloads"), "Downloads")
        XCTAssertNil(store.display("history.downloads"))
        store.reset("history.downloads")
        XCTAssertEqual(store.display("history.downloads"), "⇧⌘J")
        XCTAssertEqual(store.tip("Bookmarks", nil), "Bookmarks")
    }

    /// An extension's manifest "Ctrl" is ⌘ on a Mac (Chrome, WebKit). When
    /// Search has the ⌘ key — Raindrop.io's Ctrl+Shift+S is ⇧⌘S, Show Tabs
    /// in Sidebar — the command gets ⌃ in its place rather than no key.
    func testExtensionKeyFallsBackToControlWhenSearchHasCommand() {
        let store = ShortcutStore(settings: testWindows.preferences.store)
        let raindrop = KeyCombo("s", shift: true)
        XCTAssertEqual(store.key(for: "view.sidebar"), raindrop)
        XCTAssertEqual(store.extensionKey(asking: raindrop), KeyCombo("s", command: false, shift: true, control: true))
        // A key nobody has stays as asked.
        let free = KeyCombo("j", command: false, shift: true, option: true)
        XCTAssertEqual(store.extensionKey(asking: free), free)
        XCTAssertEqual(store.extensionKey(asking: KeyCombo(".")), KeyCombo("."))
        // Both taken: ⌘Space is the browser's, ⌃Space the Mac's.
        XCTAssertNil(store.extensionKey(asking: KeyCombo("space")))
        // A ⌃ key already (MacCtrl) that the Mac has gets nothing else.
        XCTAssertNil(store.extensionKey(asking: KeyCombo("space", command: false, control: true)))
        // Moved off Show Tabs in Sidebar, ⇧⌘S is the extension's as asked.
        store.assign(KeyCombo("s", shift: true, option: true), to: "view.sidebar")
        XCTAssertEqual(store.extensionKey(asking: raindrop), raindrop)
        store.reset("view.sidebar")
        // A plain Ctrl+letter (⌘A is the Mac's) never falls back to ⌃A,
        // the text fields' line start.
        XCTAssertNil(store.extensionKey(asking: KeyCombo("a")))
        XCTAssertNil(store.extensionKey(asking: KeyCombo("t")))
    }

    func testSpaceKeysCanMoveClearResetAndReload() {
        let store = ShortcutStore(settings: testWindows.preferences.store)
        let original = KeyCombo("1", command: false, control: true)
        let replacement = KeyCombo("1", option: true)
        XCTAssertEqual(store.customCommand(on: original)?.id, "spaces.1")
        store.assign(replacement, to: "spaces.1")
        XCTAssertNil(store.customCommand(on: original))
        XCTAssertTrue(store.isFreed(original))
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).customCommand(on: replacement)?.id, "spaces.1")
        store.clear("spaces.1")
        XCTAssertNil(store.key(for: "spaces.1"))
        XCTAssertNil(ShortcutStore(settings: testWindows.preferences.store).key(for: "spaces.1"))
        store.reset("spaces.1")
        XCTAssertEqual(store.customCommand(on: original)?.id, "spaces.1")
        XCTAssertFalse(store.anyChanged)
    }

    func testNumberKeysTrackChangesOnlyInTheirOwnApp() {
        let other = isolatedWindows()
        for window in [testWindows, other] { window.preferences.usesSpaces = true }
        let plain = KeyCombo("2")
        let control = KeyCombo("2", command: false, control: true)
        testWindows.preferences.spacesOnCommand = true
        XCTAssertEqual(testWindows.shortcuts.key(for: "spaces.2"), plain)
        XCTAssertEqual(testWindows.shortcuts.rules.tabNumber(2), control)
        XCTAssertEqual(other.shortcuts.key(for: "spaces.2"), control)
        XCTAssertTrue(other.shortcuts.rules.isReserved(plain))
        XCTAssertFalse(testWindows.shortcuts.rules.isReserved(plain))
        testWindows.preferences.usesSpaces = false
        XCTAssertEqual(testWindows.shortcuts.rules, other.shortcuts.rules)
    }

    /// ⌘1–⌘9 switch spaces and ⌃1–⌃9 pick tabs once the switch is on, as
    /// in Arc — only while spaces are on; a space's own key stays yours.
    func testSpacesOnCommandSwapsTheNumberKeys() {
        let settings = testWindows.preferences.store
        let command3 = KeyCombo("3")
        let control3 = KeyCombo("3", command: false, control: true)

        // Off: as always.
        settings.set(true, forKey: "spaces")
        settings.set(false, forKey: Preferences.spacesOnCommandKey)
        XCTAssertFalse(testWindows.shortcuts.rules.spacesOnCommand)
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(command3))
        XCTAssertFalse(testWindows.shortcuts.rules.isReserved(control3))
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).customCommand(on: control3)?.id, "spaces.3")
        XCTAssertEqual(testWindows.shortcuts.rules.tabNumbers, "⌘1–⌘9")
        XCTAssertTrue(testWindows.shortcuts.rules.holdsTabNumbers(.command))
        XCTAssertFalse(testWindows.shortcuts.rules.holdsTabNumbers(.control))

        // The switch on, spaces off: nothing changes.
        settings.set(false, forKey: "spaces")
        settings.set(true, forKey: Preferences.spacesOnCommandKey)
        XCTAssertFalse(testWindows.shortcuts.rules.spacesOnCommand)
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).key(for: "spaces.3"), control3)

        // Both on: swapped.
        settings.set(true, forKey: "spaces")
        XCTAssertTrue(testWindows.shortcuts.rules.spacesOnCommand)
        let store = ShortcutStore(settings: testWindows.preferences.store)
        XCTAssertEqual(store.key(for: "spaces.3"), command3)
        XCTAssertEqual(store.customCommand(on: command3)?.id, "spaces.3")
        XCTAssertNil(store.customCommand(on: control3))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(control3))
        XCTAssertFalse(testWindows.shortcuts.rules.isReserved(command3))
        XCTAssertTrue(testWindows.shortcuts.rules.isTabNumber(control3))
        XCTAssertFalse(testWindows.shortcuts.rules.isTabNumber(command3))
        XCTAssertEqual(testWindows.shortcuts.rules.tabNumber(9), KeyCombo("9", command: false, control: true))
        XCTAssertEqual(testWindows.shortcuts.rules.tabNumbers, "⌃1–⌃9")
        XCTAssertTrue(testWindows.shortcuts.rules.holdsTabNumbers([.control, .shift]))
        XCTAssertFalse(testWindows.shortcuts.rules.holdsTabNumbers(.command))
        XCTAssertFalse(store.anyChanged, "a swapped default is not a change of yours")

        // Words written for the usual keys say where they are now.
        XCTAssertEqual(store.relabel("Spaces, switched with ⌃1–⌃9"), "Spaces, switched with ⌘1–⌘9")
        XCTAssertEqual(store.relabel("Which tab each ⌘1–9 selects"), "Which tab each ⌃1–9 selects")

        // A space's key you moved stays moved, and the default comes back ⌘N.
        let option3 = KeyCombo("3", option: true)
        store.assign(option3, to: "spaces.3")
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).key(for: "spaces.3"), option3)
        XCTAssertEqual(store.relabel("⌃3"), "⌥⌘3")
        store.reset("spaces.3")
        XCTAssertEqual(store.key(for: "spaces.3"), command3)
        XCTAssertFalse(store.anyChanged)

        // Off again: back to ⌃N, with nothing kept.
        settings.set(false, forKey: Preferences.spacesOnCommandKey)
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).key(for: "spaces.3"), control3)
        XCTAssertEqual(store.relabel("⌃1–⌃9"), "⌃1–⌃9")
    }

    /// ⌃Tab's switcher on a key of its own, as Arc allows: ⇧ walks back,
    /// its modifiers hold it up, and ⌃Tab can go to another command.
    func testRecentTabsSwitcherCanBeRebound() {
        let store = ShortcutStore(settings: testWindows.preferences.store)
        let controlTab = KeyCombo("tab", command: false, control: true)
        let back = KeyCombo("tab", command: false, shift: true, control: true)
        XCTAssertEqual(store.key(for: Command.recentTabs), controlTab)
        XCTAssertEqual(KeyCombo.recentSwitch(controlTab, key: controlTab), false)
        XCTAssertEqual(KeyCombo.recentSwitch(back, key: controlTab), true)
        XCTAssertEqual(store.recentHold, .control)

        // Tab with ⌃ or ⌥ is a key to give; alone, with ⇧ or with ⌘ it isn't.
        XCTAssertFalse(testWindows.shortcuts.rules.isReserved(controlTab))
        XCTAssertFalse(testWindows.shortcuts.rules.isReserved(KeyCombo("tab", command: false, option: true)))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("tab", command: false)))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("tab", command: false, shift: true)))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("tab")))

        let optionE = KeyCombo("e", command: false, option: true)
        store.assign(optionE, to: Command.recentTabs)
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).key(for: Command.recentTabs), optionE)
        XCTAssertEqual(KeyCombo.recentSwitch(optionE, key: optionE), false)
        XCTAssertEqual(KeyCombo.recentSwitch(KeyCombo("e", command: false, shift: true, option: true), key: optionE), true)
        XCTAssertNil(KeyCombo.recentSwitch(controlTab, key: optionE))
        XCTAssertEqual(store.recentHold, .option)
        XCTAssertTrue(store.recentHeld([.option, .shift]))
        XCTAssertFalse(store.recentHeld([.control]))
        // ⌃Tab, freed, goes to the page — or to the command it is given.
        XCTAssertTrue(store.isFreed(controlTab))
        store.assign(controlTab, to: "tabs.next")
        XCTAssertEqual(store.customCommand(on: controlTab)?.id, "tabs.next")
        XCTAssertEqual(store.key(for: Command.recentTabs), optionE)
        store.resetAll()
        XCTAssertEqual(store.key(for: Command.recentTabs), controlTab)
    }

    func testConflictsWithSpaceKeysUseExistingReassignmentAndReset() {
        let store = ShortcutStore(settings: testWindows.preferences.store)
        let original = KeyCombo("2", command: false, control: true)
        XCTAssertFalse(testWindows.shortcuts.rules.isReserved(original))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("2")))
        XCTAssertTrue(testWindows.shortcuts.rules.isReserved(KeyCombo("c")))
        XCTAssertEqual(store.owner(of: original, except: "tabs.next")?.id, "spaces.2")
        store.assign(original, to: "tabs.next")
        XCTAssertNil(store.key(for: "spaces.2"))
        XCTAssertEqual(store.customCommand(on: original)?.id, "tabs.next")
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).customCommand(on: original)?.id, "tabs.next")
        store.reset("spaces.2")
        XCTAssertEqual(store.customCommand(on: original)?.id, "spaces.2")
        XCTAssertNil(store.key(for: "tabs.next"))
        XCTAssertEqual(ShortcutStore(settings: testWindows.preferences.store).customCommand(on: original)?.id, "spaces.2")
        store.resetAll()
        XCTAssertEqual(store.customCommand(on: original)?.id, "spaces.2")
        XCTAssertNil(testWindows.preferences.store.data(forKey: "shortcuts"))
    }

    func testSpaceKeysReadPhysicalDigitsOnOtherLayouts() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.control], timestamp: 0, windowNumber: 0, context: nil,
            characters: "&", charactersIgnoringModifiers: "&", isARepeat: false, keyCode: 18))
        XCTAssertEqual(KeyCombo(event: event), KeyCombo("1", command: false, control: true))
    }

    func testCommandArrowsMoveTheCaret() {
        XCTAssertTrue(KeyCombo("left").movesCaret)
        XCTAssertTrue(KeyCombo("right", shift: true).movesCaret)
        XCTAssertTrue(KeyCombo("up").movesCaret)
        XCTAssertTrue(KeyCombo("down", shift: true).movesCaret)
        XCTAssertTrue(KeyCombo("left", command: false, option: true).movesCaret)
        XCTAssertTrue(KeyCombo("down", command: false, shift: true, option: true).movesCaret)
        XCTAssertFalse(KeyCombo("left", control: true).movesCaret)
        XCTAssertFalse(KeyCombo("left", option: true).movesCaret)
        XCTAssertFalse(KeyCombo("[").movesCaret)
        XCTAssertFalse(KeyCombo("t").movesCaret)
        XCTAssertFalse(KeyCombo("delete").movesCaret)
    }

    /// Back and Forward set to ⌘← and ⌘→ stay out of a text field. Outside
    /// one they still navigate. For an NSTextView (such as the floating New
    /// Tab field) the key is delivered directly to the editor and consumed so
    /// the menu bar can never fire Back or Forward behind it (#1734).
    func testAReboundKeyOnlyAffectsItsOwnAppAndRelaunch() {
        let other = isolatedWindows()
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let key = KeyCombo("left")
        let previous = other.shortcuts.key(for: "tabs.back")
        XCTAssertNotEqual(previous, key)
        testWindows.shortcuts.assign(key, to: "tabs.back")
        XCTAssertEqual(browser.shortcuts.key(for: "tabs.back"), key)
        XCTAssertEqual(ShortcutStore(settings: browser.defaults).key(for: "tabs.back"), key)
        XCTAssertEqual(other.shortcuts.key(for: "tabs.back"), previous)
    }

    func testReboundArrowsYieldWhileTyping() async throws {
        _ = NSApplication.shared
        testWindows.shortcuts.resetAll()
        let registry = testWindows
        let browser = registry.makeWindow(record: WindowRecord())
        browser.welcoming = false
        browser.newsShowing = false
        let tab = try XCTUnwrap(browser.active)
        tab.show(InternalPage(.history))
        tab.show(InternalPage(.bookmarks))
        XCTAssertEqual(tab.page?.kind, .bookmarks)
        XCTAssertTrue(tab.canGoBack)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 600),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // The extra responder must be a sibling of the SwiftUI host.
        // SwiftUI owns that host's subviews and may replace them at layout.
        let root = try XCTUnwrap(window.contentView)
        let host = NSHostingView(rootView: ContentView(browser: browser))
        host.frame = root.bounds
        root.addSubview(host)
        window.orderBack(nil)
        defer {
            testWindows.shortcuts.resetAll()
            browser.windows.commands.forget(browser)
            window.contentView = nil
            window.close()
            browser.closeAll()
        }
        for _ in 0..<50 where registry.commands.keys(for: browser) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let keys = try XCTUnwrap(registry.commands.keys(for: browser))

        testWindows.shortcuts.assign(KeyCombo("left"), to: "tabs.back")
        testWindows.shortcuts.assign(KeyCombo("right"), to: "tabs.forward")

        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
        text.string = "hello"
        root.addSubview(text)
        XCTAssertTrue(window.makeFirstResponder(text))
        text.setSelectedRange(NSRange(location: 5, length: 0))

        let inField = try arrow(123, in: window)
        XCTAssertNil(keys.shortcut(inField), "⌘← is delivered straight to the editor and kept from the menu bar")
        XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertEqual(tab.page?.kind, .bookmarks)
        let forwardInField = try arrow(124, in: window)
        XCTAssertNil(keys.shortcut(forwardInField))
        XCTAssertEqual(text.selectedRange(), NSRange(location: 5, length: 0))
        XCTAssertEqual(tab.page?.kind, .bookmarks)

        tab.typing = true
        XCTAssertTrue(window.makeFirstResponder(window.contentView))
        let onPage = try arrow(123, in: window)
        XCTAssertTrue(keys.shortcut(onPage) === onPage, "A page's own field keeps ⌘← too")
        XCTAssertEqual(tab.page?.kind, .bookmarks)

        tab.typing = false
        XCTAssertNil(keys.shortcut(try arrow(123, in: window)))
        XCTAssertEqual(tab.page?.kind, .history)
        tab.typing = true
        let stay = try arrow(124, in: window)
        XCTAssertTrue(keys.shortcut(stay) === stay, "⌘→ stays put while typing")
        XCTAssertEqual(tab.page?.kind, .history)
        tab.typing = false
        XCTAssertNil(keys.shortcut(try arrow(124, in: window)))
        XCTAssertEqual(tab.page?.kind, .bookmarks)
    }

    /// Back and Forward rebound to ⌘← and ⌘→ also move the caret directly in
    /// a web page's input without passing through the menu bar (#1734).
    func testReboundArrowsMoveCaretInWebInputWithoutNavigating() async throws {
        _ = NSApplication.shared
        testWindows.shortcuts.resetAll()
        let registry = testWindows
        let browser = registry.makeWindow(record: WindowRecord())
        browser.welcoming = false
        browser.newsShowing = false
        // A blank tab is owned by its address field and can reclaim the
        // first responder. Open real content just as a page would receive it.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        try "<title>input</title><input id='i' value='hello world'>".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let tab = browser.open(file, foreground: true)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 600),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(browser: browser))
        window.orderBack(nil)
        defer {
            testWindows.shortcuts.resetAll()
            browser.windows.commands.forget(browser)
            window.contentView = nil
            window.close()
            browser.closeAll()
        }
        for _ in 0..<50 where registry.commands.keys(for: browser) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let keys = try XCTUnwrap(registry.commands.keys(for: browser))

        let web = tab.web
        for _ in 0..<100 where web.title != "input" || web.isLoading || web.window !== window {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(web.window === window)
        _ = try await web.evaluateJavaScript("var i = document.getElementById('i'); i.focus(); i.setSelectionRange(11, 11); i.selectionStart")
        XCTAssertTrue(window.makeFirstResponder(web))
        XCTAssertTrue(window.firstResponder === web)
        tab.typing = true

        testWindows.shortcuts.assign(KeyCombo("left"), to: "tabs.back")
        testWindows.shortcuts.assign(KeyCombo("right"), to: "tabs.forward")

        XCTAssertNil(keys.shortcut(try arrow(123, in: window)))
        var start: Int?
        for _ in 0..<50 {
            start = try await web.evaluateJavaScript("document.getElementById('i').selectionStart") as? Int
            if start == 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(start, 0)

        XCTAssertNil(keys.shortcut(try arrow(124, in: window)))
        var end: Int?
        for _ in 0..<50 {
            end = try await web.evaluateJavaScript("document.getElementById('i').selectionStart") as? Int
            if end == 11 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(end, 11)
    }

    func testPasteShortcutsReachTheFocusedFieldEditor() async throws {
        _ = NSApplication.shared
        testWindows.shortcuts.resetAll()
        let browser = testWindows.makeWindow(record: WindowRecord())
        try XCTUnwrap(browser.active).show(InternalPage(.settings))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = try XCTUnwrap(window.contentView)
        let hosting = NSHostingView(rootView: ContentView(browser: browser))
        hosting.frame = root.bounds
        root.addSubview(hosting)
        window.orderBack(nil)
        defer {
            browser.windows.commands.forget(browser)
            window.contentView = nil
            window.close()
            browser.closeAll()
        }

        for _ in 0..<50 where browser.windows.commands.keys(for: browser)?.shortcut == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let take = try XCTUnwrap(browser.windows.commands.keys(for: browser)?.shortcut)
        let editor = PasteRecordingEditor(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
        editor.isFieldEditor = true
        root.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))

        func key(_ flags: NSEvent.ModifierFlags, _ characters: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 9))
        }

        XCTAssertNil(take(try key(.command, "v")))
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(editor.plainPastes, 0)
        XCTAssertNil(take(try key([.command, .shift], "V")))
        XCTAssertEqual(editor.pastes, 1)
        XCTAssertEqual(editor.plainPastes, 1)

        editor.isEditable = false
        let ignored = try key(.command, "v")
        XCTAssertTrue(take(ignored) === ignored)
        XCTAssertEqual(editor.pastes, 1)
    }

    private final class PasteRecordingEditor: NSTextView {
        var pastes = 0
        var plainPastes = 0

        override func paste(_ sender: Any?) { pastes += 1 }
        override func pasteAsPlainText(_ sender: Any?) { plainPastes += 1 }
    }

    private func arrow(_ code: UInt16, in window: NSWindow) throws -> NSEvent {
        let scalar: Int = switch code {
        case 123: NSLeftArrowFunctionKey
        case 124: NSRightArrowFunctionKey
        case 125: NSDownArrowFunctionKey
        case 126: NSUpArrowFunctionKey
        default: NSLeftArrowFunctionKey
        }
        let ch = String(UnicodeScalar(scalar)!)
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.command, .numericPad, .function],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code))
    }

    func testPeekChoicePersistsAndInvalidValueKeepsDefault() {
        XCTAssertEqual(reloadedPreferences().peekClick, .shift)
        let prefs = reloadedPreferences()
        prefs.peekClick = .optionShift
        XCTAssertEqual(reloadedPreferences().peekClick, .optionShift)
        testWindows.preferences.store.set("not-a-choice", forKey: "links.peekClick")
        XCTAssertEqual(reloadedPreferences().peekClick, .shift)
    }

    func testNavigationUsesChosenPeekClickAndKeepsOtherActions() async throws {
        _ = NSApplication.shared
        let server = try LocalDownloadServer()
        defer { server.stop() }
        let browser = testWindows.makeWindow(record: WindowRecord())
        let tab = browser.benchOpen(server.url("page"))
        browser.activeID = tab.id
        let peeks = browser.prefs.peeksLinks, click = browser.prefs.peekClick
        browser.prefs.peeksLinks = true
        defer {
            browser.closePeek()
            browser.closeAll()
            browser.prefs.peeksLinks = peeks
            browser.prefs.peekClick = click
        }
        let target = server.url("destination")

        func policy(_ flags: NSEvent.ModifierFlags, type: WKNavigationType = .linkActivated,
                    download: Bool = false) async -> WKNavigationActionPolicy {
            await withCheckedContinuation { continuation in
                browser.webView(tab.web, decidePolicyFor: LinkAction(target, flags, type, download),
                                preferences: WKWebpagePreferences()) { answer, _ in
                    continuation.resume(returning: answer)
                }
            }
        }

        for choice in PeekClick.allCases where choice.modified {
            browser.prefs.peekClick = choice
            let result = await policy(choice.flags)
            XCTAssertEqual(result, .cancel)
            for _ in 0..<50 where browser.peekTab == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(browser.peekTab?.address, target)
            browser.closePeek()
        }
        browser.prefs.peekClick = .optionShift
        let ordinary = await policy([])
        XCTAssertEqual(ordinary, Browser.staying(.allow))
        let old = await policy(.shift)
        XCTAssertEqual(old, Browser.staying(.allow))
        let script = await policy([.option, .shift], type: .other)
        XCTAssertEqual(script, Browser.staying(.allow))
        let download = await policy([.option, .shift], download: true)
        XCTAssertEqual(download, .download)
        XCTAssertNil(browser.peekTab)
        let count = browser.tabs.count
        let command = await policy(.command)
        XCTAssertEqual(command, .cancel)
        XCTAssertEqual(browser.tabs.count, count + 1)
        XCTAssertNil(browser.peekTab)
        browser.prefs.peeksLinks = false
        let disabled = await policy([.option, .shift])
        XCTAssertEqual(disabled, Browser.staying(.allow))
        XCTAssertNil(browser.peekTab)
        // Middle-click (#2613): a plain click still goes through as a click.
        browser.prefs.peeksLinks = true
        browser.prefs.peekClick = .middle
        let plain = await policy([])
        XCTAssertEqual(plain, Browser.staying(.allow))
        XCTAssertNil(browser.peekTab)
    }

    /// Peek at a link on Middle-click (#2613): the middle button peeks in
    /// place of a tab behind; ⇧ with it still opens a tab, and with another
    /// choice the middle button opens a tab as before.
    func testMiddleClickPeeksWhenChosen() {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        let tab = browser.benchOpen(URL(string: "about:blank#middle")!)
        browser.activeID = tab.id
        let peeks = browser.prefs.peeksLinks, click = browser.prefs.peekClick
        defer {
            browser.closePeek()
            browser.closeAll()
            browser.prefs.peeksLinks = peeks
            browser.prefs.peekClick = click
        }
        let target = URL(string: "https://example.com/peeked")!
        browser.prefs.peeksLinks = true
        browser.prefs.peekClick = .shift
        XCTAssertFalse(browser.middlePeeks(target, from: tab, front: false), "Shift-click: the middle button opens a tab")
        browser.prefs.peekClick = .middle
        XCTAssertFalse(browser.middlePeeks(target, from: tab, front: true), "⇧ middle still opens a tab in front")
        XCTAssertFalse(browser.middlePeeks(URL(string: "about:blank")!, from: tab, front: false))
        XCTAssertTrue(browser.middlePeeks(target, from: tab, front: false))
        XCTAssertNotNil(browser.peekTab)
        browser.closePeek()
        browser.prefs.peeksLinks = false
        XCTAssertFalse(browser.middlePeeks(target, from: tab, front: false), "Peek off")
        XCTAssertEqual(PeekChoice.middle.click, .middle)
        XCTAssertEqual(PeekChoice.middle.title, "Middle-click")
    }
}

private final class LinkAction: WKNavigationAction {
    private let url: URL
    private let flags: NSEvent.ModifierFlags
    private let kind: WKNavigationType
    private let download: Bool

    init(_ url: URL, _ flags: NSEvent.ModifierFlags, _ kind: WKNavigationType, _ download: Bool) {
        self.url = url
        self.flags = flags
        self.kind = kind
        self.download = download
        super.init()
    }

    override var request: URLRequest { URLRequest(url: url) }
    override var navigationType: WKNavigationType { kind }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
    override var buttonNumber: Int { 1 }
    override var targetFrame: WKFrameInfo? { nil }
    override var shouldPerformDownload: Bool { download }
}
