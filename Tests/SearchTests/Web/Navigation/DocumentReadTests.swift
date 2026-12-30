import Combine
import XCTest
@testable import Search

@MainActor
final class DocumentReadTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testMoveToWindowPreservesTheReadAfterItsSourceCloses() throws {
        let source = testWindows.makeWindow(record: WindowRecord())
        let destination = testWindows.makeWindow(record: WindowRecord())
        defer { destination.closeAll() }
        let tab = Tab(services: source.pageServices)
        tab.restore(url: try XCTUnwrap(URL(string: "https://document.example/")), title: "Document")
        source.showRow([tab], active: tab.id)
        let result = PassthroughSubject<Int, Never>()
        var received: Int?
        tab.documentReads.observe(result) { reply in
            reply.sink { received = $0 }
        }
        source.moveToWindow(tab, destination)
        source.closeAll()
        XCTAssertTrue(destination.tabs.contains { $0 === tab })
        result.send(4)
        XCTAssertEqual(received, 4)
        XCTAssertEqual(tab.documentReads.count, 0)
    }

    func testRepliesStayWithTheDocumentAcrossConcurrentReadsAndClose() {
        let browser = testWindows.makeWindow(record: WindowRecord())
        defer { browser.closeAll() }
        let first = Tab(services: browser.pageServices)
        let second = Tab(services: browser.pageServices)
        let result = PassthroughSubject<String, Never>()
        var seen = [String]()
        func read(_ page: Tab, _ name: String) {
            page.documentReads.observe(result) { reply in
                reply.sink { seen.append(name + $0) }
            }
        }
        let outgoing = first.documentReads
        read(first, "old")
        read(first, "stale")
        read(second, "second")
        XCTAssertEqual(outgoing.count, 2)
        first.didCommit()
        XCTAssertEqual(outgoing.count, 0)
        XCTAssertEqual(second.documentReads.count, 1)
        read(first, "new")
        second.close()
        result.send("1")
        result.send("2")
        XCTAssertEqual(seen, ["new1"])
        XCTAssertEqual(first.documentReads.count, 0)
    }
}
