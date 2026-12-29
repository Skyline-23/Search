import AppKit
import Combine
import SwiftUI
import WebKit
import XCTest
@testable import Search

/// View › Extensions: the puzzle button's list from the keyboard, with the
/// tabs down the side or across the top, the button hidden or not, and the
/// column folded away.
@available(macOS 15.4, *)
@MainActor
final class ExtensionsCommandTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private final class Commands: ExtensionCommandSource {
        var items: [ShortcutStore.ExtensionCommand] = []
        var reads = 0

        func extensionCommands() -> [ShortcutStore.ExtensionCommand] {
            reads += 1
            return items
        }
    }

    func testChangingAKeyReadsOneSnapshotAndNeverWritesAnotherApplicationsCommands() async throws {
        _ = NSApplication.shared
        let keys = testWindows.shortcuts
        let folder = testFolder.appendingPathComponent("commands", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Commands", "version": "1",
            "commands": ["one": ["description": "One"], "two": ["description": "Two"]]
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
        let ext = try await WKWebExtension(resourceBaseURL: folder)
        let first = WKWebExtensionContext(for: ext), second = WKWebExtensionContext(for: ext)
        let source = Commands()
        source.items = first.commands.map {
            .init(id: "ext:test:\($0.id)", extensionName: "Commands", command: $0)
        }
        XCTAssertEqual(source.items.count, 2)
        keys.commandSource = source
        let other = try XCTUnwrap(second.commands.first { $0.id == "one" })
        let target = try XCTUnwrap(first.commands.first { $0.id == "one" })
        let assigned = KeyCombo("9", shift: true, option: true)
        keys.assign(assigned, to: "ext:test:one")
        XCTAssertEqual(target.activationKey, assigned.webKitKey)
        XCTAssertNil(other.activationKey)
        source.reads = 0
        keys.clear("ext:test:one")
        XCTAssertEqual(source.reads, 1)
        XCTAssertNil(target.activationKey)
        XCTAssertNil(other.activationKey)
    }

    func testDismissingAHiddenOrStaleCopyDoesNotInvalidateTheWindow() {
        _ = NSApplication.shared
        let extensions = testExtensions
        let saved = extensions.menuOwner
        defer { extensions.menuOwner = saved }
        let owner = ObjectIdentifier(self)
        let other = ObjectIdentifier(extensions)
        extensions.menuOwner = owner
        var updates = 0
        let watch = extensions.objectWillChange.sink { updates += 1 }
        defer { watch.cancel() }
        extensions.dismissMenu(key: owner, live: false)
        extensions.dismissMenu(key: other, live: true)
        XCTAssertEqual(updates, 0)
        XCTAssertEqual(extensions.menuOwner, owner)
        extensions.dismissMenu(key: owner, live: true)
        extensions.dismissMenu(key: owner, live: true)
        XCTAssertNil(extensions.menuOwner)
        XCTAssertEqual(updates, 1)
    }

    func testOpensAndClosesTheListInEveryLayout() async throws {
        _ = NSApplication.shared
        let prefs = testWindows.preferences
        let layout = (prefs.sidebar, prefs.sidePosition, prefs.sideIcons, prefs.hidesExtensionsDoor)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("ext-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(#"{"manifest_version": 3, "name": "Listed", "version": "1.0", "action": {}}"#.utf8)
            .write(to: source.appendingPathComponent("manifest.json"))
        let id = Crx.unpackedID(for: URL(fileURLWithPath: Crx.realPath(of: source), isDirectory: true))

        let browser = testWindows.makeWindow(record: WindowRecord())
        let extensions = browser.extensionOwner
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            extensions.menuOwner = nil
            extensions.remove(id)
            try? FileManager.default.removeItem(at: source)
            browser.windows.commands.forget(browser)
            window.contentView = nil
            window.close()
            browser.closeAll()
            (prefs.sidebar, prefs.sidePosition, prefs.sideIcons, prefs.hidesExtensionsDoor) = layout
        }
        let command = try XCTUnwrap(Command.named(Command.extensions))
        XCTAssertNil(command.defaultKey)

        extensions.installFolder(at: source, confirm: false)
        for _ in 0..<500 where extensions.contexts[id] == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(extensions.contexts[id])
        try XCTUnwrap(browser.active).show(InternalPage(.history))
        window.contentView = NSHostingView(rootView: ContentView(browser: browser))
        window.orderBack(nil)

        let key = Extensions.menuKey(browser)
        for tabs in [TabsLayout.left, .top] {
            for hidden in [false, true] {
                for folded in [false, true] {
                    let state = "\(tabs), button hidden \(hidden), folded \(folded)"
                    prefs.tabsLayout = tabs
                    prefs.hidesExtensionsDoor = hidden
                    browser.peeking = false
                    browser.folded = folded
                    try await Task.sleep(for: .milliseconds(500))

                    command.run(browser)
                    try await Task.sleep(for: .milliseconds(700))
                    XCTAssertEqual(extensions.menuOwner, key, state)
                    XCTAssertEqual(browser.peeking, folded, state)
                    XCTAssertFalse(browser.columnMotion.held, state)
                    XCTAssertEqual(window.childWindows?.count ?? 0, 1, "the list is up: \(state)")

                    command.run(browser)
                    try await Task.sleep(for: .milliseconds(500))
                    XCTAssertNil(extensions.menuOwner, state)
                    XCTAssertFalse(browser.peeking, state)
                }
            }
        }
    }
}
