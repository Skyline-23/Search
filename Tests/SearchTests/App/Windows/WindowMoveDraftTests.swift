import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class WindowMoveDraftTests: WindowTestCase {
    private var source: Browser!
    private var destination: Browser!
    private var answer: Bool?

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() {
        _ = NSApplication.shared
        answer = Ask.testing
        Ask.testing = false
        source = testWindows.makeWindow(record: WindowRecord())
        destination = testWindows.makeWindow(record: WindowRecord(space: source.spaceID))
    }

    override func tearDown() {
        Ask.testing = answer
        if !source.retired { source.closeAll() }
        if !destination.retired { destination.closeAll() }
        source = nil
        destination = nil
    }

    // PageDraftTests covers detecting edits inside WebKit. Here we control
    // when the answers arrive, including after a window has gone away.
    private func page(shared: Bool = false, shy: Bool = false) throws -> Tab {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = shared ? testWindows.directory.store(for: destination.spaceID) : .nonPersistent()
        let tab = Tab(services: testWindows.pageServices, shy: shy, configuration: config)
        source.insert(tab, at: source.tabs.count)
        _ = tab.web
        tab.setAddressOptimistically(try XCTUnwrap(URL(string: "about:blank#draft")))
        return tab
    }

    func testCancelKeepsTheWholeSelectionAndMoveReopensIt() throws {
        let clean = try page()
        let draft = try page()
        let original = draft.built
        let before = source.tabs.map(\.id)
        let other = destination.tabs.map(\.id)
        var answers: [PassthroughSubject<Bool, Never>] = []
        source.moveToWindow([clean, draft], destination) { _ in
            let answer = PassthroughSubject<Bool, Never>()
            answers.append(answer)
            return answer.eraseToAnyPublisher()
        }
        XCTAssertEqual(answers.count, 2)
        answers.last?.send(true)
        answers.last?.send(false)
        XCTAssertEqual(source.pageReads.count, 1)
        XCTAssertEqual(source.tabs.map(\.id), before)
        answers.first?.send(false)
        XCTAssertEqual(source.pageReads.count, 0)
        XCTAssertEqual(source.tabs.map(\.id), before)
        XCTAssertEqual(destination.tabs.map(\.id), other)
        XCTAssertTrue(draft.built === original)

        Ask.testing = true
        source.moveToWindow([clean, draft], destination) { Just($0 === draft).eraseToAnyPublisher() }
        XCTAssertTrue(destination.tabs.contains { $0 === clean })
        XCTAssertTrue(destination.tabs.contains { $0 === draft })
        XCTAssertTrue(draft.store === testWindows.directory.store(for: destination.spaceID))
        XCTAssertFalse(draft.built === original)
    }

    func testDestinationClosedWhileThePageAnswersKeepsTheDraftHere() throws {
        let tab = try page()
        Ask.testing = true
        let answer = PassthroughSubject<Bool, Never>()
        source.moveToWindow([tab], destination) { _ in answer.eraseToAnyPublisher() }
        destination.closeAll()
        answer.send(true)
        XCTAssertTrue(source.tabs.contains { $0 === tab })
        XCTAssertNotNil(tab.built)
    }

    func testClosingTheSourceCancelsItsOutstandingMove() throws {
        let tab = try page()
        let answer = PassthroughSubject<Bool, Never>()
        let before = destination.tabs.map(\.id)
        source.moveToWindow([tab], destination) { _ in answer.eraseToAnyPublisher() }
        XCTAssertEqual(source.pageReads.count, 1)
        source.closeAll()
        XCTAssertEqual(source.pageReads.count, 0)
        answer.send(false)
        XCTAssertEqual(destination.tabs.map(\.id), before)
    }

    func testAnEmptyAnswerCannotAuthorizeAMove() throws {
        let tab = try page()
        source.moveToWindow([tab], destination) { _ in Empty().eraseToAnyPublisher() }
        XCTAssertTrue(source.tabs.contains { $0 === tab })
        XCTAssertNotNil(tab.built)
        XCTAssertEqual(source.pageReads.count, 0)
    }

    func testPageWithoutEditsMovesWithoutAsking() throws {
        let tab = try page()
        source.moveToWindow(tab, destination)
        XCTAssertTrue(destination.tabs.contains { $0 === tab })
    }

    func testMovingToItsOwnWindowDoesNothing() throws {
        let tab = try page()
        let before = source.tabs.map(\.id)
        source.moveToWindow([tab], source) { _ in
            XCTFail("Nothing to ask: it stays")
            return Empty().eraseToAnyPublisher()
        }
        XCTAssertEqual(source.tabs.map(\.id), before)
        XCTAssertNotNil(tab.built)
    }

    func testSharedAndPrivatePagesKeepTheirDraftsWithoutAsking() throws {
        let shared = try page(shared: true)
        let shy = try page(shy: true)
        let first = shared.built, second = shy.built
        source.moveToWindow([shared, shy], destination) { _ in
            XCTFail("No page is being rebuilt")
            return Empty().eraseToAnyPublisher()
        }
        XCTAssertTrue(destination.tabs.contains { $0 === shared })
        XCTAssertTrue(destination.tabs.contains { $0 === shy })
        XCTAssertTrue(shared.built === first)
        XCTAssertTrue(shy.built === second)
    }
}
