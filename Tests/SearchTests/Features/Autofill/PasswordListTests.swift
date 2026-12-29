import XCTest
@testable import Search

final class PasswordListTests: XCTestCase {
    private actor Delayed: PasswordCatalogReading {
        private var pending: [Int: CheckedContinuation<PasswordCatalog, Never>] = [:]
        private(set) var reads = 0

        func read() async -> PasswordCatalog {
            await withCheckedContinuation { continuation in
                reads += 1
                pending[reads] = continuation
            }
        }

        func answer(_ id: Int, with entries: [Kept]) {
            pending.removeValue(forKey: id)?.resume(returning: PasswordCatalog(entries))
        }

        func untilRead(_ count: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while reads < count && ContinuousClock.now < deadline {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            XCTAssertEqual(reads, count)
        }
    }

    private let first = Kept(host: "one.test", user: "Ann")
    private let second = Kept(host: "two.test", user: "Zoe")

    func testOrderingAndMatchingKeepHTTPAndFormAccountsSeparate() throws {
        let space = try XCTUnwrap(HTTPAuthSpace(URLProtectionSpace(
            host: first.host, port: 8888, protocol: "https",
            realm: "Private", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)))
        var http = first
        http.http = space
        let other = Kept(host: first.host, user: "Aaron")
        let catalog = PasswordCatalog([second, http, other, first])
        XCTAssertEqual(catalog.count, 4)
        XCTAssertEqual(catalog.sites.map(\.host), [first.host, second.host])
        XCTAssertEqual(catalog.matching(" one.TEST ").flatMap(\.logins), [other, http, first])
        XCTAssertEqual(catalog.matching("aNN").flatMap(\.logins), [http, first])
        XCTAssertEqual(catalog.matching("private").flatMap(\.logins), [http])
        XCTAssertEqual(catalog.matching(":8888").flatMap(\.logins), [http])
        XCTAssertTrue(catalog.matching("absent").isEmpty)
    }

    @MainActor
    func testReorderedReadsAndLatestFilter() async throws {
        let source = Delayed()
        let list = PasswordList(reader: source)
        list.changed()
        XCTAssertEqual(list.count, 0)
        let one = UUID(), two = UUID()
        list.appear(one)
        list.appear(two)
        try await source.untilRead(1)
        list.changed()
        try await source.untilRead(2)
        list.hunting = "Zoe"
        await source.answer(2, with: [first, second])
        await list.settle()
        await source.answer(1, with: [first])
        await Task.yield()
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list.sites.flatMap(\.logins), [second])
        list.disappear(one)
        XCTAssertEqual(list.count, 2)
        list.disappear(two)
        XCTAssertEqual(list.count, 0)
        XCTAssertTrue(list.sites.isEmpty)
        list.changed()
        await Task.yield()
        let calls = await source.reads
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testRetiredWindowIgnoresItsReplyAndKeepsNoMetadata() async throws {
        let source = Delayed()
        var list: PasswordList? = PasswordList(reader: source)
        let released = { [weak list] in list == nil }
        list?.appear(UUID())
        try await source.untilRead(1)
        list?.close()
        list = nil
        XCTAssertTrue(released())
        await source.answer(1, with: [first])
    }

    @MainActor
    func testReadAndGroupingCanRunWhileTheMainActorAcceptsAnotherJob() async {
        let entry = first
        struct Inventory: PasswordInventory {
            let entry: Kept
            func all() -> [Kept] {
                XCTAssertFalse(Thread.isMainThread)
                return [entry]
            }
        }
        let list = PasswordList(library: Inventory(entry: entry))
        list.appear(UUID())
        await list.settle()
        XCTAssertFalse(list.loading)
        XCTAssertEqual(list.sites.first?.logins, [entry])
    }
}
