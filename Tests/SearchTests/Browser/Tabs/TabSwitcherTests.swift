import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class TabSwitcherTests: WindowTestCase {
    private final class Pictures: SwitcherPictures {
        var requests: [Tab.ID] = []
        var replies: [PassthroughSubject<NSImage?, Never>] = []
        var second: XCTestExpectation?
        var cancelled: [Tab.ID] = []

        func image(of tab: Tab) -> AnyPublisher<NSImage?, Never> {
            let reply = PassthroughSubject<NSImage?, Never>()
            requests.append(tab.id)
            replies.append(reply)
            if requests.count == 2 { second?.fulfill() }
            return reply.handleEvents(receiveCancel: { [weak self, id = tab.id] in
                self?.cancelled.append(id)
            }).eraseToAnyPublisher()
        }
    }

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testTenDistinctCardsRespectBackAndBehindPreference() {
        let switcher = TabSwitcher()
        defer { switcher.reset() }
        let back = Tab(services: testWindows.pageServices, bench: true)
        defer { back.close() }
        let ids = (0..<100).map { _ in UUID() }
        let row = [ids[0], ids[0], back.id] + ids
        switcher.left(back, alive: Set(row), current: ids[0])
        switcher.openedBehind(ids[99])
        switcher.openedBehind(UUID()) // No longer in the row.
        let rest = Array(ids[1...7])
        XCTAssertEqual(switcher.ordered(row: row, current: ids[0], behindFirst: false),
                       [ids[0], back.id, ids[99]] + rest)
        XCTAssertEqual(switcher.ordered(row: row, current: ids[0], behindFirst: true),
                       [ids[0], ids[99], back.id] + rest)
        XCTAssertEqual(switcher.ordered(row: [], current: nil, behindFirst: true), [])
    }

    func testResetCancelsDelayedRevealAndDiscardsPictures() async throws {
        let switcher = TabSwitcher()
        let first = UUID(), second = UUID()
        let address = try XCTUnwrap(URL(string: "https://example.test"))
        switcher.step(row: [first, second], current: first, backwards: false)
        switcher.step(row: [first, second], current: first, backwards: false)
        switcher.cachePreview(NSImage(size: NSSize(width: 1, height: 1)), for: first, address: address)
        XCTAssertNotNil(switcher.preview(for: first, address: address))

        switcher.reset()
        XCTAssertNil(switcher.preview(for: first, address: address))
        // A result arriving after reset cannot repopulate the cache.
        switcher.cachePreview(NSImage(size: NSSize(width: 1, height: 1)), for: first, address: address)
        XCTAssertNil(switcher.preview(for: first, address: address))

        switcher.step(row: [first, second], current: first, backwards: false)
        switcher.reset()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(switcher.visible)
        XCTAssertFalse(switcher.active)
        XCTAssertNil(switcher.selectedID)
    }

    private func pages(_ count: Int) throws -> [Tab] {
        try (0..<count).map { index in
            let tab = Tab(services: testWindows.pageServices)
            tab.setAddressOptimistically(try XCTUnwrap(URL(string: "https://example.test/\(index)")))
            return tab
        }
    }

    func testClosingABackgroundTabDropsItsPictureWithoutAnotherSwitch() throws {
        _ = NSApplication.shared
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let first = try XCTUnwrap(browser.active)
        let tabs = try pages(2)
        let switcher = browser.tabSwitcher
        let image = NSImage(size: NSSize(width: 8, height: 8))
        for tab in tabs {
            browser.prepare(tab)
            browser.insert(tab, at: browser.tabs.count)
            switcher.left(tab, alive: Set(browser.tabs.map(\.id)), current: first.id)
            switcher.cachePreview(image, for: tab.id, address: try XCTUnwrap(tab.address))
        }
        let address = try XCTUnwrap(tabs[0].address)
        XCTAssertNotNil(switcher.preview(for: tabs[0].id, address: address))
        browser.close(tabs[0])
        XCTAssertEqual(browser.activeID, first.id)
        XCTAssertNil(switcher.preview(for: tabs[0].id, address: address))
        XCTAssertNotNil(switcher.preview(for: tabs[1].id, address: tabs[1].address))
    }

    func testForgettingAPageDropsQueuedAndLatePictures() throws {
        let tabs = try pages(3)
        defer { tabs.forEach { $0.close() } }
        let pictures = Pictures()
        let switcher = TabSwitcher(pictures: pictures)
        defer { switcher.reset() }
        let row = tabs.map(\.id)
        for tab in tabs.prefix(2) { switcher.left(tab, alive: Set(row), current: row.last) }
        switcher.step(row: row, current: row[2], backwards: false)
        XCTAssertEqual(pictures.requests, [row[1]])
        switcher.forget(row[0])
        switcher.forget(row[1])
        XCTAssertEqual(pictures.cancelled, [row[1]])
        pictures.replies.last?.send(NSImage(size: NSSize(width: 8, height: 8)))
        XCTAssertEqual(pictures.requests, [row[1]])
        XCTAssertNil(switcher.preview(for: row[1], address: tabs[1].address))
    }

    func testBurstOnlyPicturesTheLastTenOneAtATime() throws {
        let tabs = try pages(14)
        let row = tabs.map(\.id)
        let pictures = Pictures()
        let switcher = TabSwitcher(pictures: pictures)
        for tab in tabs.dropLast() { switcher.left(tab, alive: Set(row), current: row.last) }
        XCTAssertTrue(pictures.requests.isEmpty)
        // Opening the switcher brings the pending picture forward.
        switcher.step(row: row, current: tabs[13].id, backwards: false)
        for id in row.dropLast().reversed().prefix(10) {
            XCTAssertEqual(pictures.requests.last, id)
            XCTAssertEqual(pictures.replies.count, 1)
            let finish = try XCTUnwrap(pictures.replies.popLast())
            finish.send(nil)
        }
        XCTAssertEqual(pictures.requests.count, 10)
        XCTAssertTrue(pictures.replies.isEmpty)
        switcher.reset()
    }

    func testReturningAndResettingDropOldPictures() throws {
        let tabs = try pages(3)
        let row = tabs.map(\.id)
        let pictures = Pictures()
        let switcher = TabSwitcher(pictures: pictures)
        switcher.left(tabs[0], alive: Set(row), current: row[1])
        switcher.left(tabs[1], alive: Set(row), current: row[0])
        switcher.step(row: row, current: row[0], backwards: false)
        XCTAssertEqual(pictures.requests, [row[1]])
        pictures.replies.last?.send(nil)
        XCTAssertEqual(pictures.requests, [row[1]])
        switcher.cancel()

        switcher.left(tabs[0], alive: Set(row), current: row[1])
        switcher.left(tabs[1], alive: Set(row), current: row[2])
        switcher.step(row: row, current: row[2], backwards: false)
        switcher.reset()
        pictures.replies.last?.send(NSImage(size: NSSize(width: 1, height: 1)))
        XCTAssertEqual(pictures.requests, [row[1], row[1]])
        XCTAssertNil(switcher.preview(for: tabs[1]))
    }

    func testASlowPageDoesNotBlockOtherPicturesOrAdvanceTwice() async throws {
        let tabs = try pages(4)
        let row = tabs.map(\.id)
        let second = expectation(description: "next page gets its turn")
        let pictures = Pictures()
        pictures.second = second
        let switcher = TabSwitcher(pictures: pictures)
        defer { switcher.reset() }
        for tab in tabs.dropLast() { switcher.left(tab, alive: Set(row), current: row.last) }
        switcher.step(row: row, current: row[3], backwards: false)
        await fulfillment(of: [second], timeout: 2)
        guard pictures.replies.count == 2 else { return XCTFail("Expected two pending pictures") }
        pictures.replies[0].send(nil)
        XCTAssertEqual(pictures.replies.count, 2)
        pictures.replies[1].send(nil)
        XCTAssertEqual(pictures.replies.count, 3)
    }

    func testWaitingForAPictureDoesNotKeepAClosedTabAlive() throws {
        let switcher = TabSwitcher()
        weak var closed: Tab?
        try autoreleasepool {
            let tab = try XCTUnwrap(pages(1).first)
            closed = tab
            switcher.left(tab, alive: [tab.id])
        }
        XCTAssertNil(closed)
        switcher.reset()
    }
}
