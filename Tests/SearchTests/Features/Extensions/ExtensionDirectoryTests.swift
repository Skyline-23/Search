import AppKit
import Combine
import ExtensionEvents
import WebKit
import XCTest
@testable import Search

@available(macOS 15.4, *)
@MainActor
final class ExtensionDirectoryTests: WindowTestCase {
    func testSpeechUsesOneVoicePerApplicationWithoutSystemAudio() {
        let other = isolatedWindows()
        let first = testExtensions.devices.speech
        let second = other.pageServices.extensions.owner(for: Profile.personalID).devices.speech
        first.speak("one", enqueue: false, voice: nil, rate: nil)
        XCTAssertTrue(first.isSpeaking)
        XCTAssertFalse(second.isSpeaking)
        second.speak("two", enqueue: false, voice: nil, rate: nil)
        first.stop()
        XCTAssertFalse(first.isSpeaking)
        XCTAssertTrue(second.isSpeaking)
    }

    func testReloadDetachesOldPanelAndHeaderResultsAndEndsOnlyItsOwnActivity() {
        let a = testWindows.pageServices.extensions.owner(for: Profile.personalID)
        let other = isolatedWindows()
        let b = other.pageServices.extensions.owner(for: Profile.personalID)
        let id = "installed-twice"
        let first = a.runs[id], sibling = b.runs[id]
        XCTAssertTrue(a.runs[id] === first)
        XCTAssertFalse(sibling === first)
        XCTAssertFalse(sibling.inspectors === first.inspectors)
        first.panel.path = "default.html"
        first.panel.opensOnClick = true
        first.panel.enabled = false
        first.panel.tabs[8] = ("only.html", true)
        first.panel.tabs[9] = (nil, true)
        first.popups["*"] = "popup.html"
        XCTAssertEqual(first.panel.options(for: 9).path, "default.html")
        XCTAssertFalse(first.panel.options(for: 9).ownPath)
        XCTAssertTrue(first.panel.options(for: 8).enabled)
        XCTAssertTrue(first.panel.options(for: 8).ownPath)
        XCTAssertFalse(first.panel.options(for: nil).enabled)
        XCTAssertEqual(first.panel.options(for: 8).path, "only.html")
        XCTAssertNil(sibling.panel.options(for: 8).path)
        XCTAssertFalse(sibling.panel.opensOnClick)
        XCTAssertTrue(sibling.popups.isEmpty)
        var releases: [String] = []
        first.keepAwake = AnyCancellable { releases.append("first") }
        sibling.keepAwake = AnyCancellable { releases.append("other") }
        a.runs.unload(id)
        a.runs.unload(id)
        XCTAssertEqual(releases, ["first"])
        first.headers = ("1.0", ["late": []])
        let replacement = a.runs[id]
        XCTAssertFalse(replacement.inspectors === first.inspectors)
        XCTAssertNil(replacement.headers)
        XCTAssertNil(sibling.headers)
        XCTAssertTrue(replacement.popups.isEmpty)
        XCTAssertFalse(replacement.panel.opensOnClick)
        XCTAssertTrue(b.runs[id] === sibling)
        b.retire()
        XCTAssertEqual(releases, ["first", "other"])
    }

    @MainActor private final class SocketPort: ExtensionEventPort {
        let input = PassthroughSubject<Any, Error>()
        var messages: AnyPublisher<Any, Error> { input.eraseToAnyPublisher() }
        var replies: [[String: Any]] = []
        var isDisconnected = false

        func deliver(_ event: [String: Any]) { replies.append(event) }
        func stopListening() {
            isDisconnected = true
            input.send(completion: .finished)
        }
    }

    func testSocketAcknowledgesAnOpenRequestOnlyOnceItArrives() {
        let port = SocketPort()
        let socket = ExtensionSocket.Connection(port: port, origin: "chrome-extension://fixture",
                                                profile: UUID(), proxy: testExtensions.proxy)
        let owner = ExtensionConnections()
        owner.open(socket)
        // WebKit dropped the first open. A premature ready stops retries
        // and leaves the extension's WebSocket in CONNECTING forever.
        XCTAssertTrue(port.replies.isEmpty)
        port.input.send(["unrelated": true])
        XCTAssertTrue(port.replies.isEmpty)
        // An invalid address exercises the acknowledgement without network I/O.
        port.input.send(["open": "invalid"])
        XCTAssertEqual(port.replies.compactMap { $0["ready"] as? Bool }, [true])
        XCTAssertEqual(port.replies.first?["ready"] as? Bool, true)
        XCTAssertEqual(port.replies.last?["closed"] as? Int, 1006)
        XCTAssertTrue(port.isDisconnected)
        withExtendedLifetime(owner) {}
    }

    func testBackgroundTabCannotBorrowAnExtensionIconFromTheFrontProfile() throws {
        final class MenuIcons: ExtensionIconSource {
            let image = NSImage(size: NSSize(width: 16, height: 16))
            func iconForMenu(_ id: String) -> NSImage? { id == "fixture" ? image : nil }
        }

        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        registerForTest(browser)
        let tab = browser.newTab()
        let icons = browser.pageServices.display.icons
        let menu = MenuIcons()
        icons.extensionIcons = menu
        for scheme in ["chrome-extension", "webkit-extension"] {
            let address = try XCTUnwrap(URL(string: "\(scheme)://fixture/index.html"))
            XCTAssertTrue(icons.cached(for: address) === menu.image)
            XCTAssertNil(icons.cached(for: address, tab: tab))
        }
    }

    func testTwoRegistriesWithTheSameProfileKeepWindowsAndGesturesApart() throws {
        _ = NSApplication.shared
        let other = isolatedWindows()
        let first = testWindows.makeWindow(record: WindowRecord())
        let second = other.makeWindow(record: WindowRecord())
        registerForTest(first)
        registerForTest(second)

        let a = first.extensionOwner
        let b = second.extensionOwner
        XCTAssertEqual(a.profile, b.profile)
        let local = first.pageServices.extensions.safariApplications
        XCTAssertEqual(local.map(\.lastPathComponent), ["Applications"])
        XCTAssertNotEqual(local, second.pageServices.extensions.safariApplications)
        XCTAssertTrue(Set(local).isDisjoint(with: SafariApps.places))
        first.defaults.set(true, forKey: SafariApps.key)
        XCTAssertTrue(a.defaults.bool(forKey: SafariApps.key))
        XCTAssertFalse(second.defaults.bool(forKey: SafariApps.key))
        XCTAssertFalse(a.fetch === b.fetch)
        a.defaults.set(false, forKey: ExtensionFetch.key)
        XCTAssertFalse(a.fetch.on)
        XCTAssertTrue(b.fetch.on)
        a.fetch.note(["extension": "example"])
        XCTAssertTrue(b.fetch.trace.isEmpty)
        XCTAssertEqual(a.fetch.trace.count, 1)
        a.fetch.clearTrace()
        XCTAssertTrue(a.fetch.trace.isEmpty)
        XCTAssertTrue(a.browser === first)
        XCTAssertTrue(b.browser === second)
        XCTAssertFalse(a.controller === b.controller)
        XCTAssertFalse(a.proxyAuth === b.proxyAuth)
        XCTAssertFalse(a.identity === b.identity)
        XCTAssertFalse(a.capture === b.capture)
        XCTAssertFalse(a.offscreen === b.offscreen)
        let scripts = try XCTUnwrap(a.pageScripts)
        XCTAssertTrue(testWindows.pageServices.extensions.ownsPages(scripts))
        XCTAssertFalse(other.pageServices.extensions.ownsPages(scripts))
        XCTAssertFalse(try XCTUnwrap(a.controller.configuration.defaultWebsiteDataStore).isPersistent)
        XCTAssertNotEqual(a.package("same-id"), b.package("same-id"))

        let key = "same-id"
        a.defaults.set(true, forKey: key)
        a.clicked[key] = Date()
        a.pressed[key] = Date()
        a.touched[key] = Date()
        XCTAssertTrue(a.justUsed(key))
        XCTAssertFalse(b.justUsed(key))
        XCTAssertNil(b.pressed[key])
        XCTAssertNil(b.defaults.object(forKey: key))
    }

    func testOneProfileCanFinishAMovedTabWhileAnotherCancelsTheSameExtension() async throws {
        _ = NSApplication.shared
        let other = isolatedWindows()
        let source = testWindows.makeWindow(record: WindowRecord())
        let destination = testWindows.makeWindow(record: WindowRecord())
        let independent = other.makeWindow(record: WindowRecord())
        for browser in [source, destination, independent] {
            registerForTest(browser)
            browser.newTab()
        }
        // Receiving a tab removes the window's initial blank tab. Leave an
        // ordinary page alongside the sign-in so closing it keeps the window.
        let original = destination.newTab()
        original.restore(url: try XCTUnwrap(URL(string: "https://example.invalid/")), title: "Original")
        let a = source.newTab(), b = independent.newTab()
        let id = "fixture"
        let callback = try XCTUnwrap(URL(string: "https://fixture.chromiumapp.org/return"))
        let first = source.extensionOwner.identity, second = independent.extensionOwner.identity
        let accepted = Task { try await first.wait(for: a.id, extension: id, in: testWindows, context: nil) }
        let cancelled = Task { try await second.wait(for: b.id, extension: id, in: other, context: nil) }
        defer { accepted.cancel(); cancelled.cancel() }
        // A nested redirect is intercepted but cannot finish the sign-in.
        func waiting(_ browser: Browser, _ tab: Search.Tab) -> Bool {
            ExtensionAuth.intercept(callback, mainFrame: false, browser: browser, from: tab.web)
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while (!waiting(source, a) || !waiting(independent, b)), ContinuousClock.now < deadline {
            await Task.yield()
        }
        guard waiting(source, a), waiting(independent, b) else { return XCTFail("Both requests must be pending") }
        source.moveToWindow(a, destination)
        XCTAssertTrue(destination.tabs.contains(where: { $0 === a }))
        second.forget(id)
        do {
            _ = try await cancelled.value
            XCTFail("An unloaded extension must not receive a callback")
        } catch is ExtensionAuth.Declined {}
        XCTAssertFalse(waiting(independent, b))
        XCTAssertFalse(ExtensionAuth.intercept(callback, mainFrame: true, browser: independent, from: a.web))
        guard ExtensionAuth.intercept(callback, mainFrame: true, browser: destination, from: a.web) else {
            return XCTFail("The original authorized tab should still complete")
        }
        let received = try await accepted.value
        XCTAssertEqual(received, callback)
        XCTAssertFalse(destination.tabs.contains(where: { $0 === a }))
        XCTAssertTrue(destination.tabs.contains(where: { $0 === original }))
        XCTAssertTrue(independent.tabs.contains(where: { $0 === b }))
    }

    func testDeletingASeparateProfileCannotRedirectAnImportOrErasePersonal() throws {
        let registry = isolatedWindows { $0.preferences.profileExtensions = true }
        let profiles = registry.directory.profiles
        let work = profiles.add(named: "Work")
        let personal = Profile.personalID
        let directory = registry.pageServices.extensions
        let home = directory.owner(for: personal)
        let other = try XCTUnwrap(directory.importTarget(work.id, from: personal))
        XCTAssertFalse(home === other)
        XCTAssertTrue(other === directory.importTarget(nil, from: work.id))
        home.defaults.set("keep", forKey: "probe")
        other.defaults.set("delete", forKey: "probe")
        let item = other.package("fixture")
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)

        registry.preferences.profileExtensions = false
        XCTAssertTrue(directory.separate, "Existing web views keep their controllers until a restart")
        profiles.delete(work.id)
        XCTAssertNil(directory.importTarget(work.id, from: personal))
        XCTAssertNil(directory.importTarget(nil, from: work.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.path))
        XCTAssertNil(other.defaults.object(forKey: "probe"))
        XCTAssertTrue(home === directory.owner(for: personal))
        XCTAssertEqual(home.defaults.string(forKey: "probe"), "keep")
    }

    func testDeletingASharingProfileKeepsTheControllerAndItsSettings() {
        let directory = testWindows.pageServices.extensions
        let work = testWindows.directory.profiles.add(named: "Work")
        let home = testExtensions
        XCTAssertTrue(home === directory.owner(for: work.id))
        home.defaults.set("keep", forKey: "probe")
        testWindows.preferences.profileExtensions = true
        testWindows.directory.profiles.delete(work.id)
        XCTAssertFalse(directory.separate)
        XCTAssertTrue(home === testExtensions)
        XCTAssertEqual(home.defaults.string(forKey: "probe"), "keep")
    }
}
