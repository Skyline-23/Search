import WebKit
import XCTest
@testable import Search

/// No process-wide override of the on-device model. Tests can hold
/// a response while the page moves, closes or changes its settings.
@MainActor
final class SampleTitles: TabTitleModel {
    private(set) var asked: [String] = []
    var hold = false
    private var reply: CheckedContinuation<Void, Never>?
    var waiting: Bool { reply != nil }

    func answer(title: String, address: URL?) async -> String? {
        asked.append(title)
        if hold { await withCheckedContinuation { reply = $0 } }
        return "Short title: Tidy " + title.split(separator: " ").prefix(3).joined(separator: " ")
    }

    func resume() {
        let current = reply
        reply = nil
        current?.resume()
    }
}

@MainActor
class TitleTestCase: WindowTestCase {
    let model = SampleTitles()

    override func configure(_ app: inout AppDependencies) {
        app.pages.display.titleModel = model
        app.pages.display.titleDelay = .milliseconds(10)
    }

    override func tearDown() async throws {
        model.hold = false
        model.resume()
        try await super.tearDown()
    }
}

@MainActor
final class TidyTitlesTests: TitleTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private var tabs: [Tab] = []

    override func setUp() async throws {
        try await super.setUp()
        testWindows.preferences.tidiesTitles = true
    }

    override func tearDown() async throws {
        tabs.forEach { $0.close() }
        tabs = []
        try await super.tearDown()
    }

    private let long = "How to bake sourdough bread at home: a beginner's guide | The Kitchen Blog"
    private let kitchen = URL(string: "https://kitchen.example/sourdough")!

    func testTheAnswerIsCleanedToOneShortLine() {
        XCTAssertEqual(TidyTitles.clean("Short title: \"Sourdough bread guide.\"\nand more", from: long), "Sourdough bread guide")
        XCTAssertEqual(TidyTitles.clean("  “Inbox” ", from: long), "Inbox")
        XCTAssertEqual(TidyTitles.clean("YouTube", from: "YouTube"), "")
        XCTAssertEqual(TidyTitles.clean("", from: long), "")
        XCTAssertEqual(TidyTitles.clean("Twenty-six letters, near", from: "Twenty-six letters, nearly"), "")
        XCTAssertEqual(TidyTitles.clean("Twenty-six", from: "Twenty-six letters, nearly"), "Twenty-six")
        let cut = TidyTitles.clean(String(repeating: "word ", count: 30), from: String(repeating: "x", count: 400))
        XCTAssertTrue(cut.hasSuffix("…"))
        XCTAssertLessThanOrEqual(cut.count, TidyTitles.longest + 1)
    }

    func testTheModelIsToldWhereAPageIsOnTheWebOnly() {
        XCTAssertEqual(TidyTitles.place(of: URL(string: "https://kitchen.example/sourdough?q=secret#step-3")), "kitchen.example/sourdough")
        XCTAssertEqual(TidyTitles.place(of: URL(fileURLWithPath: "/Users/someone/Documents/notes.html")), "")
        XCTAssertEqual(TidyTitles.place(of: nil), "")
    }

    func testShownForItsOwnTitleOnlyAndNeverOverAName() {
        let tab = tidying()
        tab.restore(url: kitchen, title: long)
        XCTAssertEqual(tab.label, long, "the page's own title until the tidy one comes")
        until("tidied") { tab.label == "Tidy How to bake" }

        let next = "Rye bread with seeds, a recipe for the weekend | The Kitchen Blog"
        tab.restore(url: URL(string: "https://kitchen.example/rye")!, title: next)
        XCTAssertEqual(tab.label, next)
        until("tidied again") { tab.label == "Tidy Rye bread with" }

        tab.restore(url: kitchen, title: long)
        XCTAssertEqual(tab.label, "Tidy How to bake")

        tab.name = "Bread"
        XCTAssertEqual(tab.label, "Bread")
        tab.name = nil
        XCTAssertEqual(tab.label, "Tidy How to bake")

        tab.restore(url: URL(string: "https://example.com")!, title: "Example Domain")
        spin(0.2)
        XCTAssertEqual(tab.label, "Example Domain")

        tab.restore(url: kitchen, title: long)
        XCTAssertEqual(tab.label, "Tidy How to bake")
        testWindows.preferences.tidiesTitles = false
        XCTAssertEqual(tab.label, long)
    }

    func testACountInFrontIsTheSameTitle() {
        XCTAssertEqual(TidyTitles.plain("(3) Inbox - Example Mail"), "Inbox - Example Mail")
        XCTAssertEqual(TidyTitles.plain("[12] • Inbox"), "Inbox")
        XCTAssertEqual(TidyTitles.plain("(99+) Inbox"), "Inbox")
        XCTAssertEqual(TidyTitles.plain("(Draft) Inbox"), "(Draft) Inbox")
        XCTAssertEqual(TidyTitles.plain("(3)"), "(3)")

        let tab = tidying()
        tab.restore(url: kitchen, title: "(3) " + long)
        until("tidied") { tab.label != "(3) " + long }
        let worn = tab.label

        tab.restore(url: kitchen, title: "(4) " + long)
        XCTAssertEqual(tab.label, worn)
        tab.restore(url: kitchen, title: long)
        XCTAssertEqual(tab.label, worn)
        spin(0.2)
        XCTAssertEqual(model.asked.count, 1)
    }

    func testAPrivateTabsTitleIsNeverAsked() {
        let shy = tidying(shy: true)
        shy.restore(url: kitchen, title: long)
        spin(0.3)
        XCTAssertEqual(shy.label, long)
        XCTAssertEqual(model.asked, [])

        let open = tidying()
        open.restore(url: kitchen, title: long)
        XCTAssertEqual(open.label, long)
        until("tidied in its own turn") { open.label == "Tidy How to bake" }
        XCTAssertEqual(model.asked.count, 1)
        XCTAssertEqual(shy.label, long, "nor given what another tab's title became")
    }

    func testANameOrTurningOffWhileTheModelAnswers() {
        model.hold = true

        let tab = tidying()
        tab.restore(url: kitchen, title: long)
        until("asked") { model.waiting }
        tab.name = "Bread"
        model.resume()
        spin(0.1)
        XCTAssertNil(tab.tidy)
        XCTAssertEqual(tab.label, "Bread")
        tab.name = nil
        XCTAssertEqual(tab.label, "Tidy How to bake")

        let rye = "Rye bread with seeds, a recipe for the weekend | The Kitchen Blog"
        let other = tidying()
        other.restore(url: URL(string: "https://kitchen.example/rye")!, title: rye)
        until("asked again") { model.waiting }
        testWindows.preferences.tidiesTitles = false
        model.resume()
        spin(0.1)
        testWindows.preferences.tidiesTitles = true
        XCTAssertNil(other.tidy)
        XCTAssertEqual(other.label, rye)
    }

    func testTabsThatDontShowTheirTitleAreNotAsked() {
        let named = tidying()
        named.restore(url: kitchen, title: long, name: "Bread")
        let popup = tidying()
        popup.popup = true
        popup.restore(url: kitchen, title: long)
        spin(0.3)
        XCTAssertEqual(named.label, "Bread")
        XCTAssertEqual(popup.label, "kitchen.example")
        XCTAssertEqual(model.asked, [])
    }

    func testOneTabIsAskedAboutOnceWhileItWaits() {
        model.hold = true
        let first = tidying()
        first.restore(url: kitchen, title: long)
        until("asked") { model.waiting }
        let second = tidying()
        let rye = "Rye bread with seeds, a recipe for the weekend | The Kitchen Blog"
        second.restore(url: URL(string: "https://kitchen.example/rye")!, title: "(1) " + rye)
        spin(0.1)
        second.restore(url: URL(string: "https://kitchen.example/rye")!, title: "(2) " + rye)
        spin(0.1)
        while model.waiting {
            model.resume()
            spin(0.1)
        }
        XCTAssertEqual(model.asked.count, 2)
    }

    func testPendingAnswersAndCachedTitlesAreLocalToTheApplication() {
        let second = SampleTitles()
        let windows = isolatedWindows { app in
            app.pages.display.titleModel = second
            app.pages.display.titleDelay = .zero
        }
        windows.preferences.tidiesTitles = true
        let peer = Tab(services: windows.pageServices, bench: true)
        defer { peer.close() }
        model.hold = true
        let first = tidying()
        first.restore(url: kitchen, title: long)
        until("first application is waiting") { model.waiting }
        peer.restore(url: kitchen, title: long)
        until("second application answered independently") { peer.tidy != nil }
        XCTAssertNil(first.tidy)
        testWindows.preferences.tidiesTitles = false
        model.resume()
        XCTAssertEqual(peer.label, "Tidy How to bake")
        testWindows.preferences.tidiesTitles = true
        model.hold = false
        let next = tidying()
        next.restore(url: kitchen, title: long)
        until("same title is asked in its own application") { next.tidy != nil }
        XCTAssertEqual(model.asked.count, 2)
        XCTAssertEqual(second.asked.count, 1)
    }

    func testAnOutstandingAnswerDoesNotRetainOrPopulateAClosedPage() {
        model.hold = true
        weak var closed: Tab?
        autoreleasepool {
            let tab = Tab(services: testWindows.pageServices, bench: true)
            closed = tab
            tab.restore(url: kitchen, title: long)
            until("asked") { model.waiting }
            tab.close()
        }
        until("released before the model answers") { closed == nil }
        model.hold = false
        model.resume()
        let next = tidying()
        next.restore(url: kitchen, title: long)
        until("fresh result") { next.tidy != nil }
        XCTAssertEqual(model.asked.count, 2)
    }

    private func tidying(shy: Bool = false) -> Tab {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let tab = Tab(services: testWindows.pageServices, shy: shy, configuration: configuration)
        tabs.append(tab)
        return tab
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func until(_ what: String, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(3)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(done(), what)
    }
}
