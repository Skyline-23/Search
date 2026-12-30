import AppKit
import Foundation
import XCTest
@testable import Search

@available(macOS 15.4, *)
@MainActor
final class ExtensionUpdateTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testUpdatePermissionDefersWithoutWindowAndReturnCancelsRetry() async throws {
        _ = NSApplication.shared
        let extensions = testExtensions
        XCTAssertNil(extensions.answerForTests)
        XCTAssertFalse(NSApp.windows.contains { $0.isVisible && $0.canBecomeMain })
        let deferred = await extensions.ask(install: "Synthetic update", wants: ["Read history"], icon: nil, updating: true)
        XCTAssertFalse(deferred)

        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        let retry = Task { await extensions.ask(install: "Synthetic update", wants: ["Read history"], icon: nil, updating: true) }
        for _ in 0..<100 {
            if window.attachedSheet != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let sheet = try XCTUnwrap(window.attachedSheet)
        func buttons(in view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
        }
        let controls = buttons(in: try XCTUnwrap(sheet.contentView))
        let cancel = try XCTUnwrap(controls.first { $0.title == "Cancel" })
        let confirm = try XCTUnwrap(controls.first { $0.title == "Add Extension" })
        XCTAssertTrue(sheet.defaultButtonCell === cancel.cell, "Return must cancel the update")
        XCTAssertEqual(confirm.keyEquivalent, "")
        cancel.performClick(nil)
        let accepted = await retry.value
        XCTAssertFalse(accepted)
    }

    func testRecentStartupStillSchedulesLaterChecks() throws {
        _ = NSApplication.shared
        let extensions = testExtensions
        XCTAssertTrue(extensions.installed.isEmpty, "This test must never update real extensions")
        guard extensions.installed.isEmpty else { return }
        let key = Extensions.checkedKey
        let kept = [key, Extensions.retryKey, Extensions.failuresKey].map { ($0, testWindows.preferences.store.object(forKey: $0)) }
        defer {
            for (name, value) in kept {
                if let value { testWindows.preferences.store.set(value, forKey: name) } else { testWindows.preferences.store.removeObject(forKey: name) }
            }
        }
        testWindows.preferences.store.removeObject(forKey: Extensions.retryKey)
        testWindows.preferences.store.removeObject(forKey: Extensions.failuresKey)
        let recent = Date()
        testWindows.preferences.store.set(recent, forKey: key)
        extensions.checkForUpdates()
        let timer = try XCTUnwrap(extensions.updateClock)
        XCTAssertTrue(timer.isValid)
        XCTAssertEqual(timer.timeInterval, 3600)
        XCTAssertEqual(testWindows.preferences.store.object(forKey: key) as? Date, recent)
        extensions.checkForUpdates()
        XCTAssertTrue(extensions.updateClock === timer)

        // Fire the real timer after a simulated day asleep, without waiting a day.
        testWindows.preferences.store.set(Date().addingTimeInterval(-86400), forKey: key)
        timer.fire()
        let checked = try XCTUnwrap(testWindows.preferences.store.object(forKey: key) as? Date)
        XCTAssertLessThan(abs(checked.timeIntervalSinceNow), 2)
        timer.fire()
        XCTAssertEqual(testWindows.preferences.store.object(forKey: key) as? Date, checked)
        XCTAssertTrue(timer.isValid)
    }

    func testFailedCheckRetriesSoonerThenBacksOffToADay() {
        XCTAssertEqual(Extensions.retryDelay(failures: 1), 3600)
        XCTAssertEqual(Extensions.retryDelay(failures: 2), 7200)
        XCTAssertEqual(Extensions.retryDelay(failures: 3), 4 * 3600)
        XCTAssertEqual(Extensions.retryDelay(failures: 5), 16 * 3600)
        XCTAssertEqual(Extensions.retryDelay(failures: 6), Extensions.checkEvery)
        XCTAssertEqual(Extensions.retryDelay(failures: 40), Extensions.checkEvery)

        let now = Date()
        // A day after the last check that worked, and not before.
        XCTAssertTrue(Extensions.updateDue(checked: nil, retry: nil, now: now))
        XCTAssertFalse(Extensions.updateDue(checked: now.addingTimeInterval(-3600), retry: nil, now: now))
        XCTAssertTrue(Extensions.updateDue(checked: now.addingTimeInterval(-21 * 3600), retry: nil, now: now))
        // After a failure the planned retry decides, whatever the last good check:
        // an hour on, the hourly tick (up to five minutes early against it) runs it.
        let recent = now.addingTimeInterval(-60)
        XCTAssertFalse(Extensions.updateDue(checked: recent, retry: now.addingTimeInterval(3600), now: now))
        XCTAssertTrue(Extensions.updateDue(checked: recent, retry: now.addingTimeInterval(3600), now: now.addingTimeInterval(3600 - 30)))
        XCTAssertFalse(Extensions.updateDue(checked: .distantPast, retry: now.addingTimeInterval(7200), now: now.addingTimeInterval(3600)))
    }

    func testAProbeCanRedirectOnlyItsOwnUpdateChecks() async {
        let a = RecordingStore(), b = RecordingStore()
        let first = Browsers.isolated(application: isolatedApplication(extensionRequests: a))
        let second = Browsers.isolated(application: isolatedApplication(extensionRequests: b))
        let local = first.pageServices.extensions.owner(for: Profile.personalID)
        let normal = second.pageServices.extensions.owner(for: Profile.personalID)
        local.updateEndpoint = "http://127.0.0.1:8123/fixture"
        let item = Installed(id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", name: "Offline update",
                             version: "1", enabled: false, fromStore: true, permissions: [])
        _ = await local.update(item)
        _ = await normal.update(item)
        XCTAssertEqual(a.request?.url?.host, "127.0.0.1")
        XCTAssertEqual(b.request?.url?.host, "clients2.google.com")
        XCTAssertEqual(a.request?.value(forHTTPHeaderField: "X-Goog-Update-AppId"), item.id)
        XCTAssertEqual(a.request?.url?.query, b.request?.url?.query)
        XCTAssertEqual(Crx.downloadURL(for: item.id).host, "clients2.google.com")
    }

    func testPendingUpdateIsNotStartedTwiceAndFailureAllowsRetry() async {
        _ = NSApplication.shared
        let response = UpdateResponse()
        let application = isolatedApplication(extensionRequests: response)
        let windows = Browsers.isolated(application: application)
        let extensions = windows.pageServices.extensions.owner(for: Profile.personalID)
        let item = Installed(id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", name: "Synthetic update",
                             version: "1", enabled: false, fromStore: true, permissions: [])
        let started = expectation(description: "First update requested")
        response.started = started
        let first = Task { await extensions.update(item) }
        await fulfillment(of: [started], timeout: 5)
        await extensions.update(item)
        XCTAssertEqual(response.count, 1, "A pending request must not be duplicated")
        response.fail()
        let firstAnswered = await first.value
        XCTAssertFalse(firstAnswered, "A check with no answer is a failure, to be tried again soon")

        let retried = expectation(description: "Failed update can be retried")
        response.started = retried
        let retry = Task { await extensions.update(item) }
        await fulfillment(of: [retried], timeout: 5)
        XCTAssertEqual(response.count, 2)
        let answered = await retry.value
        XCTAssertFalse(answered, "The retried request also failed offline")
    }
}

@MainActor
private final class UpdateResponse: ExtensionRequests {
    private var pending: CheckedContinuation<Void, Never>?
    private(set) var count = 0
    var started: XCTestExpectation?

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        XCTAssertEqual(request.url?.host, "clients2.google.com")
        count += 1
        let signal = started
        started = nil
        if count == 1 {
            await withCheckedContinuation { continuation in
                pending = continuation
                signal?.fulfill()
            }
        } else {
            signal?.fulfill()
        }
        throw URLError(.notConnectedToInternet)
    }

    func fail() {
        let reply = pending
        pending = nil
        reply?.resume()
    }
}

@MainActor
private final class RecordingStore: ExtensionRequests {
    private(set) var request: URLRequest?

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        self.request = request
        throw URLError(.notConnectedToInternet)
    }
}
