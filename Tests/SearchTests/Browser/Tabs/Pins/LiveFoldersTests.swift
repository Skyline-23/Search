import Combine
import XCTest
@testable import Search

/// Check persistence, layout and imports using an in-memory feed.
final class LiveFoldersTests: XCTestCase {
    // MARK: - the file

    private func liveFolder(_ name: String = "Feed", in parent: UUID? = nil) -> PinFolder {
        PinFolder(id: UUID(), name: name, parent: parent, feed: URL(string: "https://x.example/feed")!,
                  items: [FeedItem(id: UUID(), title: "Post", link: URL(string: "https://x.example/p")!)])
    }

    func testALiveFolderRoundTripsAndAPlainOneIsWrittenAsBefore() throws {
        let space = UUID()
        let live = liveFolder(), plain = PinFolder(id: UUID(), name: "Work")
        let data = try XCTUnwrap(PinFolders.encode([space: [live, plain]]))
        XCTAssertEqual(PinFolders.decode(data), [space: [live, plain]])
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any]).keys
        XCTAssertFalse(keys.contains("feed"))
        XCTAssertFalse(keys.contains("items"))
    }

    func testAnOlderFileReadsAsPlainFolders() throws {
        let id = UUID()
        let json = #"{"id":"\#(id.uuidString)","name":"Work","collapsed":true}"#
        let read = try JSONDecoder().decode(PinFolder.self, from: Data(json.utf8))
        XCTAssertEqual(read, PinFolder(id: id, name: "Work", collapsed: true))
        XCTAssertFalse(read.isLive)
    }

    func testPostsThatDontReadLeaveTheFolderLiveAndEmpty() throws {
        let id = UUID()
        let json = #"{"id":"\#(id.uuidString)","name":"F","feed":"https://x.example/f","items":[{"title":3}]}"#
        let read = try JSONDecoder().decode(PinFolder.self, from: Data(json.utf8))
        XCTAssertTrue(read.isLive)
        XCTAssertNil(read.items)
    }

    // MARK: - what goes where

    func testItsPostsAreDrawnUnderItAndFoldAway() {
        var live = liveFolder()
        let lines = PinTree.lines(pins: [], folders: [live])
        XCTAssertEqual(lines.count, 2)
        guard case .item(let item, let folder, 1) = lines[1] else { return XCTFail("\(lines)") }
        XCTAssertEqual(item.title, "Post")
        XCTAssertEqual(folder, live.id)
        live.collapsed = true
        XCTAssertEqual(PinTree.lines(pins: [], folders: [live]).count, 1)
    }

    func testNoPinAndNoFolderGoesInOne() {
        let live = liveFolder()
        let work = PinFolder(id: UUID(), name: "Work")
        let folders = [live, work]
        XCTAssertFalse(PinTree.canMake(in: live.id, in: folders))
        XCTAssertFalse(PinTree.canMove(work.id, into: live.id, in: folders))
        XCTAssertTrue(PinTree.canMove(live.id, into: work.id, in: folders))
        // A folder or a pin that says it is in one is at the top.
        let inside = PinFolder(id: UUID(), name: "In", parent: live.id)
        XCTAssertNil(PinTree.sanitized([live, inside])[1].parent)
        let pin = UUID()
        XCTAssertEqual(PinTree.lines(pins: [(pin, live.id)], folders: [live]).last, .pin(pin, depth: 0))
        // Never offered as a place to move to.
        XCTAssertEqual(PinFolderMenu.entries(folders).map(\.folder.id), [work.id])
    }

    func testAPinLetGoOverOneOrItsPostsMovesNothing() {
        let live = liveFolder()
        let item = live.items![0]
        let carried = UUID()
        let lines: [(line: PinTree.Line, frame: CGRect)] = [
            (.folder(live, depth: 0), CGRect(x: 0, y: 0, width: 200, height: 24)),
            (.item(item, folder: live.id, depth: 1), CGRect(x: 0, y: 26, width: 200, height: 28)),
            (.pin(carried, depth: 0), CGRect(x: 0, y: 56, width: 200, height: 28)),
        ]
        XCTAssertNil(PinTree.place(y: 10, lines: lines, folders: [carried: nil], carrying: carried))
        XCTAssertNil(PinTree.place(y: 40, lines: lines, folders: [carried: nil], carrying: carried))
    }

    func testAnArcImportNeverFillsALiveFolderOfTheSameName() {
        let live = liveFolder("Reading")
        let arc: [ArcSidebar.Node] = [.folder(ArcSidebar.Folder(title: "Reading", items: [
            .item(ArcSidebar.Item(title: "Page", url: URL(string: "https://p.example/")!)),
        ]))]
        let (folders, pages) = PinTree.fromArc(arc, into: [live])
        XCTAssertEqual(folders.count, 2)
        XCTAssertNotEqual(pages.first?.folder, live.id)
        // And an import's sweep of empty folders leaves it.
        XCTAssertEqual(PinTree.withoutEmpty([live], keeping: [], pins: []).map(\.id), [live.id])
    }
}

@MainActor
private final class FeedFixture: FeedLoading {
    var response: Result<Feed.Read, Feed.Problem> = .failure(.network)
    private(set) var requests: [URL] = []

    func load(_ url: URL) async -> Result<Feed.Read, Feed.Problem> {
        requests.append(url)
        return response
    }
}

extension LiveFoldersTests {
    @MainActor
    func testRefreshIsSharedWithinOneLibraryAndKeepsSiblingApplicationsIndependent() async throws {
        let library = PinLibrary.isolated, sibling = PinLibrary.isolated
        let space = UUID(), folder = liveFolder()
        let url = try XCTUnwrap(folder.feed)
        for pins in [library, sibling] { pins.setFolders(space, [folder], from: nil) }
        let reader = FeedFixture()
        let xml = "<rss><channel><title>F</title><item><title>Fresh</title><link>https://x.example/p</link></item></channel></rss>"
        reader.response = .success(try XCTUnwrap(Feed.parse(Data(xml.utf8), url: url)))
        let first = LiveFolders(library: library, preferences: isolatedPreferences(), reader: reader)
        let second = LiveFolders(library: sibling, preferences: isolatedPreferences(), reader: OfflineFeeds())

        let ready = expectation(description: "both subscribers and the second application finish")
        ready.expectedFulfillmentCount = 3
        var subscriptions = Set<AnyCancellable>()
        for owner in [first, first, second] {
            owner.refresh(folder.id, in: space).sink { ready.fulfill() }.store(in: &subscriptions)
        }
        var renamed = folder
        renamed.name = "Reading"
        library.setFolders(space, [renamed], from: nil)
        await fulfillment(of: [ready], timeout: 3)
        XCTAssertEqual(reader.requests, [url])
        XCTAssertEqual(library.folders(space).first?.name, "Reading")
        XCTAssertEqual(library.folders(space).first?.items?.first?.title, "Fresh")
        XCTAssertEqual(library.folders(space).first?.items?.first?.id, folder.items?.first?.id)
        XCTAssertTrue(first.failed.isEmpty)
        XCTAssertTrue(second.failed.contains(folder.id))
        XCTAssertEqual(sibling.folders(space), [folder])
        withExtendedLifetime(subscriptions) {}
    }

    @MainActor
    func testChangingAFeedAndDeletingAFolderDiscardsOldRefreshes() async throws {
        let pins = PinLibrary.isolated, reader = FeedFixture()
        let space = UUID(), original = liveFolder()
        pins.setFolders(space, [original], from: nil)
        let owner = LiveFolders(library: pins, preferences: isolatedPreferences(), reader: reader)
        let finished = expectation(description: "stale and cancelled refreshes both unblock the caller")
        finished.expectedFulfillmentCount = 2
        var subscriptions = Set<AnyCancellable>()
        owner.refresh(original.id, in: space).sink { finished.fulfill() }.store(in: &subscriptions)
        var replacement = original
        replacement.feed = URL(string: "https://x.example/new")
        pins.setFolders(space, [replacement], from: nil)
        owner.refresh(original.id, in: space).sink { finished.fulfill() }.store(in: &subscriptions)
        owner.forget(original.id)
        pins.setFolders(space, [], from: nil)
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertTrue(reader.requests.isEmpty)
        XCTAssertTrue(owner.failed.isEmpty)
        XCTAssertTrue(pins.folders(space).isEmpty)
        withExtendedLifetime(subscriptions) {}
    }

    @MainActor
    func testOldResponseCannotMarkAReplacementAsFailed() async throws {
        let pins = PinLibrary.isolated, reader = FeedFixture()
        let space = UUID(), original = liveFolder()
        pins.setFolders(space, [original], from: nil)
        let owner = LiveFolders(library: pins, preferences: isolatedPreferences(), reader: reader)
        let ready = expectation(description: "the original request completed")
        let subscription = owner.refresh(original.id, in: space).sink { ready.fulfill() }
        var replacement = original
        replacement.feed = URL(string: "https://x.example/other")
        pins.setFolders(space, [replacement], from: nil)
        await fulfillment(of: [ready], timeout: 3)
        XCTAssertEqual(reader.requests, [try XCTUnwrap(original.feed)])
        XCTAssertTrue(owner.failed.isEmpty)
        XCTAssertEqual(pins.folders(space), [replacement])
        withExtendedLifetime(subscription) {}
    }

    func testFeedReadersHaveNoCookiesCredentialsOrDiskCache() {
        let configuration = FeedSession.configuration()
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 30)
    }
}
