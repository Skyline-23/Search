import XCTest
@testable import DevToolsFull

@MainActor
final class ConsoleFormatterTests: XCTestCase {
    private let object = ConsoleRemoteObject(type: "object", objectId: "one")
    private var key: String { ConsoleCustomFormatting.key(object, config: nil) }
    private var reply: ConsoleCustomFormatting.Reply {
        .init(json: #""ready""#, hasBody: true, formatter: 2, objects: [:])
    }

    private func makeStore() -> DeveloperConsoleStore {
        DeveloperConsoleStore(defaults: DevMemoryDefaults(), commands: nil)
    }

    func testHeaderAndBodyReceiveOneResultWithoutPolling() async throws {
        let store = makeStore()
        let header = try XCTUnwrap(store.beginFormatting(.header, object: object, config: nil))
        XCTAssertNil(store.beginFormatting(.header, object: object, config: nil))
        let body = try XCTUnwrap(store.beginFormatting(.body, object: object, config: nil))
        XCTAssertNil(store.beginFormatting(.body, object: object, config: nil))
        header.finish(reply)
        body.finish(reply)
        header.finish(nil)
        body.finish(nil)
        guard case .header(let preview) = store.customHeaders[key] else { return XCTFail("Expected header") }
        XCTAssertEqual(preview.header, .text("ready"))
        XCTAssertEqual(preview.formatter, 2)
        XCTAssertEqual(store.customBodies[key]?.body, .text("ready"))
        XCTAssertTrue(store.formatRequests.isEmpty)
    }

    func testResetDropsStaleResultsWithReusedObjectIDs() async throws {
        let store = makeStore()
        let old = try XCTUnwrap(store.beginFormatting(.header, object: object, config: nil))
        let body = try XCTUnwrap(store.beginFormatting(.body, object: object, config: nil))
        old.command = Task { try? await Task.sleep(for: .seconds(10)) }
        let command = try XCTUnwrap(old.command)
        store.reset()
        XCTAssertTrue(command.isCancelled)
        let current = try XCTUnwrap(store.beginFormatting(.header, object: object, config: nil))
        old.finish(reply)
        body.finish(reply)
        XCTAssertEqual(store.customHeaders[key], .loading)
        XCTAssertNil(store.customBodies[key])
        current.finish(nil)
        XCTAssertEqual(store.customHeaders[key], ConsoleCustomPreviewState.none)
    }

    func testExpiredRequestFallsBackAndCannotAffectAnotherStore() async throws {
        let store = makeStore()
        let other = makeStore()
        let early = try XCTUnwrap(store.beginFormatting(.header, object: object, config: nil, within: .milliseconds(10)))
        let live = try XCTUnwrap(other.beginFormatting(.header, object: object, config: nil))
        let limit = ContinuousClock.now + .seconds(2)
        while !store.formatRequests.isEmpty && .now < limit { try await Task.sleep(for: .milliseconds(5)) }
        early.finish(reply)
        XCTAssertEqual(store.customHeaders[key], ConsoleCustomPreviewState.none)
        XCTAssertEqual(other.customHeaders[key], .loading)
        other.disconnect()
        live.finish(reply)
        XCTAssertTrue(other.formatRequests.isEmpty)
        XCTAssertNil(other.customHeaders[key])
    }
}
