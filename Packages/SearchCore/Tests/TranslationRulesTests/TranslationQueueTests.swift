import TranslationRules
import XCTest

final class TranslationQueueTests: XCTestCase {
    func testOnlyOneConsumerAndOneReplyPerBatch() async throws {
        let queue = TranslationQueue()
        let first = await queue.takeBatches()
        let second = await queue.takeBatches()
        XCTAssertNil(second)
        var batches = try XCTUnwrap(first).makeAsyncIterator()
        async let text = queue.translate(["hello"])
        let next = await batches.next()
        let batch = try XCTUnwrap(next)
        XCTAssertEqual(batch.strings, ["hello"])
        await queue.complete(batch, with: .success(["hola"]))
        await queue.complete(batch, with: .success(["late"]))
        let result = try await text
        XCTAssertEqual(result, ["hola"])
        await queue.close()
        let last = await batches.next()
        XCTAssertNil(last)
    }

    func testCancellationAndLateRepliesCannotResolveAnotherRequest() async throws {
        let queue = TranslationQueue()
        let stream = await queue.takeBatches()
        var batches = try XCTUnwrap(stream).makeAsyncIterator()
        let first = Task { try await queue.translate(["first"]) }
        let one = await batches.next()
        let cancelled = try XCTUnwrap(one)
        first.cancel()
        do {
            _ = try await first.value
            XCTFail("A cancelled request returned a value")
        } catch is CancellationError {}
        let stillWaiting = await queue.isPending(cancelled)
        XCTAssertFalse(stillWaiting)
        async let second = queue.translate(["second"])
        let two = await batches.next()
        let next = try XCTUnwrap(two)
        XCTAssertEqual(next.strings, ["second"])
        await queue.complete(cancelled, with: .success(["stale"]))
        await queue.complete(next, with: .success(["two"]))
        let result = try await second
        XCTAssertEqual(result, ["two"])
        await queue.close()
    }

    func testFailureDoesNotEndTheSession() async throws {
        enum Missing: Error { case language }
        let queue = TranslationQueue()
        let stream = await queue.takeBatches()
        var batches = try XCTUnwrap(stream).makeAsyncIterator()
        async let first = queue.translate(["one"])
        let failed = await batches.next()
        await queue.complete(try XCTUnwrap(failed), with: .failure(Missing.language))
        do {
            _ = try await first
            XCTFail("The translation error was lost")
        } catch Missing.language {}
        async let second = queue.translate(["two"])
        let next = await batches.next()
        await queue.complete(try XCTUnwrap(next), with: .success(["dos"]))
        let result = try await second
        XCTAssertEqual(result, ["dos"])
        await queue.close()
    }

    func testClosingOneSessionFailsOnlyItsPendingWork() async throws {
        let a = TranslationQueue(), b = TranslationQueue()
        let stream = await a.takeBatches()
        var batches = try XCTUnwrap(stream).makeAsyncIterator()
        async let waiting = a.translate(["unfinished"])
        let next = await batches.next()
        let batch = try XCTUnwrap(next)
        await b.close()
        await b.complete(batch, with: .success(["wrong session"]))
        await a.close()
        await a.close()
        do {
            _ = try await waiting
            XCTFail("Closing should reject pending work")
        } catch is CancellationError {}
        do {
            _ = try await a.translate(["late"])
            XCTFail("A closed session accepted another request")
        } catch is CancellationError {}
        let unavailable = await b.takeBatches()
        XCTAssertNil(unavailable)
    }
}
