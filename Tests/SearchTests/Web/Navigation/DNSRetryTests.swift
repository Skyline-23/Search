import AppKit
import XCTest
import WebKit
@testable import Search

/// A site that couldn't be found is tried again by itself, as Chrome does
/// (idea 1284): after 1, 3 and 8 seconds while its tab is in sight, never
/// for a form or a POST, never for an address that was only a guess at
/// what was typed, and no more once you go elsewhere.
@MainActor
final class DNSRetryTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private let site = URL(string: "https://slackmojis.com/")!

    func testWordingNoLongerSaysTheSiteDoesNotExist() {
        XCTAssertEqual(DNSRetryPolicy.trying, "Couldn't find this site. Trying again…")
        XCTAssertTrue(DNSRetryPolicy.gaveUp.hasPrefix("Couldn't find this site.\n"))
        XCTAssertTrue(DNSRetryPolicy.gaveUp.contains("Check the address or your connection."))
        XCTAssertFalse(DNSRetryPolicy.gaveUp.contains("No site"))
    }

    // MARK: a tab's tries

    private func tab(inSight: Bool = true) -> (Tab, DNSRetry, Counter) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let tab = Tab(services: testWindows.pageServices, shy: true, configuration: configuration)
        let retry = tab.dnsRetry
        let counter = Counter()
        retry.sight = { _ in counter.inSight }
        counter.inSight = inSight
        retry.load = { _ in counter.loads += 1 }
        return (tab, retry, counter)
    }

    final class Counter { var loads = 0; var inSight = true }

    /// What Browser.fail does with a lookup failure.
    private func fail(_ tab: Tab, _ url: URL, known: Bool = false) {
        tab.failed(at: url)
        tab.failure = tab.dnsRetry.failed(url) { _ in known }
    }

    func testTriesThreeTimesWithBackoffThenGivesUp() {
        let (tab, retry, counter) = tab()
        retry.going(to: site, method: "GET", form: false)
        fail(tab, site)
        XCTAssertEqual(tab.failure, DNSRetryPolicy.trying)
        XCTAssertEqual(retry.nextWait, 1)
        XCTAssertTrue(retry.pending)
        for (n, wait) in [(1, 3.0), (2, 8.0)] {
            retry.fire()
            XCTAssertEqual(counter.loads, n)
            retry.going(to: site, method: "GET", form: false)   // the try itself
            fail(tab, site)
            XCTAssertEqual(tab.failure, DNSRetryPolicy.trying)
            XCTAssertEqual(retry.nextWait, wait)
        }
        retry.fire()
        XCTAssertEqual(counter.loads, 3)
        fail(tab, site)
        XCTAssertEqual(tab.failure, DNSRetryPolicy.gaveUp)
        XCTAssertNil(retry.nextWait)
        XCTAssertFalse(retry.pending)
        XCTAssertEqual(retry.done, 3)
    }

    func testAPageThatArrivesEndsTheTries() {
        let (tab, retry, counter) = tab()
        fail(tab, site)
        XCTAssertTrue(retry.pending)
        tab.failure = nil   // the page came (Browser's didCommit)
        XCTAssertFalse(retry.pending)
        retry.fire()
        XCTAssertEqual(counter.loads, 0)
    }

    func testGoingElsewhereEndsTheTries() {
        let (tab, retry, counter) = tab()
        fail(tab, site)
        retry.going(to: URL(string: "https://example.com/")!, method: "GET", form: false)
        XCTAssertFalse(retry.pending)
        retry.fire()
        XCTAssertEqual(counter.loads, 0)
    }

    func testAPostIsNotTried() {
        let (tab, retry, counter) = tab()
        retry.going(to: site, method: "POST", form: true)
        fail(tab, site)
        XCTAssertEqual(tab.failure, DNSRetryPolicy.gaveUp)
        XCTAssertFalse(retry.pending)
        retry.fire()
        XCTAssertEqual(counter.loads, 0)
    }

    func testATypedGuessIsTriedOnlyForASiteYouKnow() {
        let typo = URL(string: "https://gogle.cmo/")!
        let (tab, retry, _) = tab()
        retry.typedGuess(typo)
        retry.going(to: typo, method: "GET", form: false)
        fail(tab, typo, known: false)
        XCTAssertEqual(tab.failure, DNSRetryPolicy.gaveUp)

        let (known, knownRetry, _) = self.tab()
        knownRetry.typedGuess(site)
        knownRetry.going(to: site, method: "GET", form: false)
        fail(known, site, known: true)
        XCTAssertEqual(known.failure, DNSRetryPolicy.trying)
    }

    func testABackgroundTabWaitsToBeLookedAt() {
        let (tab, retry, counter) = tab(inSight: false)
        fail(tab, site)
        XCTAssertEqual(tab.failure, DNSRetryPolicy.trying)
        XCTAssertTrue(retry.waitingForSight)
        retry.fire()   // the time came, nobody looking
        XCTAssertEqual(counter.loads, 0)
        XCTAssertTrue(retry.waitingForSight)
        counter.inSight = true
        retry.fire()   // looked at (DNSRetry.shown)
        XCTAssertEqual(counter.loads, 1)
        XCTAssertFalse(retry.waitingForSight)
    }

    func testANetworkChangeTriesAtOnce() {
        let (tab, retry, counter) = tab()
        fail(tab, site)
        XCTAssertEqual(counter.loads, 0)
        DNSRetry.networkChanged()
        XCTAssertEqual(counter.loads, 1)
        XCTAssertFalse(retry.pending)
    }

    // MARK: a connection cut, or none at all

    private func fail(_ tab: Tab, _ url: URL, _ reason: DNSRetryPolicy.Reason) {
        tab.failed(at: url)
        tab.failure = tab.dnsRetry.failed(url, reason) { _ in false }
    }

    func testACutConnectionIsTriedThenSaysSo() {
        let (tab, retry, counter) = tab()
        // An address typed for the first time: nothing says it's a typo.
        retry.typedGuess(site)
        for _ in 0..<3 {
            retry.going(to: site, method: "GET", form: false)
            fail(tab, site, .lost)
            XCTAssertEqual(tab.failure, DNSRetryPolicy.lostTrying)
            retry.fire()
        }
        fail(tab, site, .lost)
        XCTAssertEqual(counter.loads, 3)
        XCTAssertEqual(tab.failure, DNSRetryPolicy.lost)
        XCTAssertFalse(retry.pending)
    }

    func testACutPostIsNotSentAgain() {
        for reason in [DNSRetryPolicy.Reason.lost, .offline] {
            let (tab, retry, counter) = tab()
            retry.going(to: site, method: "POST", form: true)
            fail(tab, site, reason)
            XCTAssertEqual(tab.failure, DNSRetryPolicy.gaveUp(reason))
            retry.fire()
            DNSRetry.networkChanged()
            XCTAssertEqual(counter.loads, 0)
        }
    }

    func testACutLoadNobodySawAskedForIsNotSentAgain() {
        let (tab, retry, counter) = tab()
        fail(tab, site, .lost)
        XCTAssertEqual(tab.failure, DNSRetryPolicy.lost)
        XCTAssertFalse(retry.pending)
        XCTAssertEqual(counter.loads, 0)
    }

    func testAPostToTheAddressBeingTriedEndsItsTries() {
        let (tab, retry, counter) = tab()
        retry.going(to: site, method: "GET", form: false)
        fail(tab, site, .lost)
        XCTAssertTrue(retry.pending)
        retry.going(to: site, method: "POST", form: false)
        XCTAssertFalse(retry.pending)
        fail(tab, site, .lost)
        XCTAssertEqual(tab.failure, DNSRetryPolicy.lost)
        XCTAssertFalse(retry.pending)
        XCTAssertEqual(counter.loads, 0)
    }

    func testStoppingEndsTheTriesAndSaysSo() {
        let (tab, retry, counter) = tab()
        for _ in 0..<3 { fail(tab, site, .offline); retry.fire() }
        fail(tab, site, .offline)
        retry.stopped()
        XCTAssertEqual(tab.failure, DNSRetryPolicy.offline)
        DNSRetry.networkChanged()
        XCTAssertFalse(retry.pending)
        XCTAssertEqual(counter.loads, 3)
    }

    /// A network that comes and goes: one load for each change at most, and
    /// none while one is under way.
    func testAFlappingNetworkAsksOncePerFailure() {
        let (tab, retry, counter) = tab()
        for _ in 0..<3 { fail(tab, site, .offline); retry.fire() }
        fail(tab, site, .offline)
        for _ in 0..<20 { DNSRetry.networkChanged() }
        XCTAssertEqual(counter.loads, 4)
    }

    func testWithNoNetworkThePageWaitsForItToComeBack() {
        let (tab, retry, counter) = tab()
        for _ in 0..<3 {
            fail(tab, site, .offline)
            retry.fire()
        }
        fail(tab, site, .offline)
        XCTAssertEqual(counter.loads, 3)
        XCTAssertTrue(retry.waitingForNetwork)
        XCTAssertNil(retry.nextWait)
        XCTAssertEqual(tab.failure, DNSRetryPolicy.offlineWaiting)
        // Out of sight as the network comes back: once it is looked at.
        counter.inSight = false
        DNSRetry.networkChanged()
        XCTAssertEqual(counter.loads, 3)
        XCTAssertTrue(retry.waitingForSight)
        counter.inSight = true
        retry.fire()
        XCTAssertEqual(counter.loads, 4)
        XCTAssertFalse(retry.pending)
        // Its tries start over.
        fail(tab, site, .offline)
        XCTAssertEqual(retry.nextWait, 3)
    }

    func testGoingElsewhereStopsWaitingForTheNetwork() {
        let (tab, retry, counter) = tab()
        for _ in 0..<3 { fail(tab, site, .offline); retry.fire() }
        fail(tab, site, .offline)
        retry.going(to: URL(string: "https://example.com/")!, method: "GET", form: false)
        DNSRetry.networkChanged()
        XCTAssertEqual(counter.loads, 3)
        XCTAssertFalse(retry.pending)
    }

    func testTheTimerFiresByItself() {
        let (tab, _, counter) = tab()
        fail(tab, site)
        let tried = expectation(description: "tried after a second")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            XCTAssertEqual(counter.loads, 1)
            tried.fulfill()
        }
        wait(for: [tried], timeout: 3)
    }
}
