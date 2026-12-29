import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class AddressWorkerTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// Finish an old result after a newer one, even if the caller cancelled.
    /// A real worker cooperates, but correctness must not depend on it.
    private actor PausedFirst: AddressSearching {
        private let started: XCTestExpectation
        private var waiting: CheckedContinuation<Void, Never>?
        private var wasReleased = false
        private(set) var queries: [String] = []

        init(_ started: XCTestExpectation) { self.started = started }

        func matches(_ input: AddressInput) async -> AddressMatches? {
            let result = input.rank { false }
            queries.append(input.text)
            if queries.count == 1, !wasReleased {
                await withCheckedContinuation { continuation in
                    waiting = continuation
                    started.fulfill()
                }
            }
            return result
        }

        func release() {
            wasReleased = true
            waiting?.resume()
            waiting = nil
        }
    }

    private func withWindow(worker: any AddressSearching = AddressWorker(),
                            run: (Browser) async throws -> Void) async rethrows {
        _ = NSApplication.shared
        let profile = Profiles.shared.add(named: "Address tests")
        defer { Profiles.shared.delete(profile.id) }
        var app = AppDependencies.live
        app.makeAddressWorker = { worker }
        let record = WindowRecord(space: profile.home)
        let browser = Browser(record: record, dependencies: app.window(for: record, in: Browsers.isolated(application: app)))
        defer { browser.closeAll() }
        let prefs = browser.prefs
        let settings = (prefs.engineSuggests, prefs.commandBar, prefs.searchesSites, prefs.returnTakesTop, prefs.keywords)
        defer {
            (prefs.engineSuggests, prefs.commandBar, prefs.searchesSites, prefs.returnTakesTop, prefs.keywords) = settings
        }
        prefs.engineSuggests = false
        prefs.commandBar = false
        prefs.searchesSites = true
        prefs.returnTakesTop = false
        prefs.keywords = []
        browser.history.settleLoad()
        browser.editing = true
        try await run(browser)
    }

    func testSupersedingAndResolvingAreDifferentOneShotDeliveries() async {
        await withWindow { window in
            let query = AddressQuery()
            let first = query.start(in: window, text: "old")
            var events = [String]()
            let old = first.matches.sink(receiveCompletion: { _ in events.append("old finished") },
                                         receiveValue: { _ in XCTFail("Cancelled request delivered a value") })
            let second = query.start(in: window, text: "new")
            let current = second.matches.sink(receiveCompletion: { _ in events.append("new finished") },
                                              receiveValue: { result in
                XCTAssertNil(result)
                events.append("resolve")
            })
            query.resolve()
            query.resolve()
            XCTAssertEqual(events, ["old finished", "resolve", "new finished"])
            await first.task.value
            await second.task.value
            withExtendedLifetime((old, current)) {
                XCTAssertEqual(events, ["old finished", "resolve", "new finished"])
            }
        }
    }

    func testStartingAnotherQueryInsideDeliveryKeepsTheNextSubscription() async {
        await withWindow { window in
            let query = AddressQuery()
            let first = query.start(in: window, text: "one")
            var subscription: AnyCancellable?
            var seen = 0
            let original = first.matches.sink { matches in
                XCTAssertNotNil(matches)
                seen += 1
                subscription = query.start(in: window, text: "two").matches.sink { next in
                    XCTAssertNil(next)
                    seen += 1
                }
            }
            await first.task.value
            query.resolve()
            withExtendedLifetime((original, subscription)) { XCTAssertEqual(seen, 2) }
        }
    }

    func testSlowResultCannotReplaceMoreRecentText() async throws {
        let started = expectation(description: "first result prepared")
        let worker = PausedFirst(started)
        try await withWindow(worker: worker) { window in
            let old = try XCTUnwrap(window.userTyped("older"))
            await fulfillment(of: [started], timeout: 5)
            await window.userTyped("newer")?.value
            let current = window.offers
            XCTAssertFalse(current.isEmpty)
            await worker.release()
            await old.value
            XCTAssertEqual(window.typed, "newer")
            XCTAssertEqual(window.offers, current)
        }
    }

    func testDeletionAndImportDuringLookupRetryOnlyTheCurrentRevision() async throws {
        let started = expectation(description: "old revision prepared")
        let worker = PausedFirst(started)
        try await withWindow(worker: worker) { window in
            let removed = try XCTUnwrap(URL(string: "https://old.example/"))
            let added = try XCTUnwrap(URL(string: "https://new.example/"))
            window.history.record(removed, title: "lavender")
            window.bookmarks.adopt([.site("lavender", removed)])
            let request = try XCTUnwrap(window.userTyped("lavender"))
            await fulfillment(of: [started], timeout: 5)
            window.history.forget()
            window.bookmarks.adopt([.site("lavender", added)])
            await worker.release()
            await request.value
            let calls = await worker.queries
            XCTAssertEqual(calls, ["lavender", "lavender"])
            XCTAssertEqual(window.offers.first?.url, added)
            XCTAssertFalse(window.offers.contains { $0.url == removed })
            XCTAssertEqual(window.offers, window.placeOffers(for: "lavender").offers)
        }
    }

    func testSwitchingTabsDiscardsThePreviousEditorsReply() async throws {
        let started = expectation(description: "reply held while switching")
        let worker = PausedFirst(started)
        try await withWindow(worker: worker) { window in
            let task = try XCTUnwrap(window.userTyped("private draft"))
            await fulfillment(of: [started], timeout: 5)
            window.newTab()
            let expected = (window.typed, window.offers, window.ending)
            await worker.release()
            await task.value
            XCTAssertEqual(window.typed, expected.0)
            XCTAssertEqual(window.offers, expected.1)
            XCTAssertEqual(window.ending, expected.2)
        }
    }

    func testImmediateArrowKeysAndTabUseTheLatestEditOnly() async throws {
        try await withWindow { window in
            let visit = try XCTUnwrap(URL(string: "https://unusual.test/"))
            window.history.record(visit, title: "Fresh page")
            window.typed = "stale"
            let query = try XCTUnwrap(window.userTyped("unusu"))
            XCTAssertTrue(window.offers.isEmpty)
            window.walk(1)
            XCTAssertEqual(window.picked, 0)
            XCTAssertEqual(window.offers.first?.url, visit)
            await query.value
            XCTAssertEqual(window.picked, 0)
            let site = try XCTUnwrap(window.userTyped("reddit"))
            XCTAssertTrue(window.lockSiteOffer())
            XCTAssertEqual(window.siteChip?.host, "reddit.com")
            await site.value
            XCTAssertNil(window.siteOffer)
        }
    }

    func testImmediateReturnUsesTheSameTopPlaceAsTheCompletedLookup() async throws {
        try await withWindow { window in
            let page = try XCTUnwrap(URL(string: "https://target.example/"))
            window.history.record(page, title: "Bluebird meeting")
            window.prefs.returnTakesTop = true
            let query = try XCTUnwrap(window.userTyped("bluebird meeting"))
            window.submit()
            await query.value
            XCTAssertEqual(window.active?.address, page)
        }
    }

    func testTypedAndDeletedTextPreserveRankingWithoutReinsertingTheSuffix() async throws {
        try await withWindow { window in
            let page = try XCTUnwrap(URL(string: "https://unusual.test/"))
            window.history.record(page, title: "대한민국 소식")
            window.bookmarks.adopt([.site("대한민국", page)])
            for text in ["unusu", "대한민국", "대한국민", "뉴스", "예시", "unusu"] {
                await window.userTyped(text)?.value
                let expected = window.placeOffers(for: text)
                XCTAssertEqual(window.offers, expected.offers)
                XCTAssertEqual(window.ending, expected.ending)
            }
            XCTAssertNotNil(window.ending)
            await window.userTyped("unus", completion: .disabled)?.value
            XCTAssertNil(window.ending)
            XCTAssertEqual(window.completed, "unus")
            XCTAssertEqual(window.offers.first?.url, page)
        }
    }

    func testTabEditAndRenameNeverSharePendingCompletions() async throws {
        try await withWindow { window in
            let page = try XCTUnwrap(URL(string: "https://unusual.test/"))
            window.history.record(page, title: "Bluebird meeting")
            let tab = try XCTUnwrap(window.active)
            tab.restore(url: page, title: "Bluebird meeting")
            window.editing = false
            window.beginTabEdit(tab, card: true)
            await window.userEditedTab("unusu")?.value
            XCTAssertEqual(window.tabOffers.first?.url, page)
            let task = try XCTUnwrap(window.userEditedTab("second edit"))
            window.cancelTabEdit()
            await task.value
            XCTAssertTrue(window.tabOffers.isEmpty)
            XCTAssertTrue(window.tabDraft.isEmpty)
            window.beginTabRename(tab)
            XCTAssertNil(window.userEditedTab("unusu"))
            XCTAssertEqual(window.tabDraft, "unusu")
            XCTAssertTrue(window.tabOffers.isEmpty)
        }
    }
}
