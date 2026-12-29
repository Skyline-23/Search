import TranslationRules
import XCTest

@MainActor
final class TranslationWorkerTests: XCTestCase {
    private actor Session: TextTranslating {
        enum Response { case uppercase, loseBoundary, cancel }
        let response: Response
        private(set) var calls: [[String]] = []

        init(_ response: Response = .uppercase) { self.response = response }

        func translate(_ strings: [String]) async throws -> [String] {
            calls.append(strings)
            switch response {
            case .uppercase:
                return strings.map { $0.uppercased() }
            case .loseBoundary:
                return strings.map { $0.contains("[1]") ? "joined" : $0.uppercased() }
            case .cancel:
                withUnsafeCurrentTask { $0?.cancel() }
                return strings.map { _ in "stale" }
            }
        }
    }

    private func word(_ value: String, id: Int = 1) throws -> TranslationUnit {
        try XCTUnwrap(TranslationUnit(id: id, parts: [value], gaps: [false], fixed: [false]))
    }

    func testRejectsIncompletePageRecords() {
        XCTAssertNil(TranslationUnit(id: 1, parts: [], gaps: [], fixed: []))
        XCTAssertNil(TranslationUnit(id: 1, parts: ["x"], gaps: [], fixed: [false]))
        XCTAssertNil(TranslationUnit(id: 1, parts: ["x"], gaps: [false], fixed: []))
    }

    func testFirstSliceIsSmallAndAllNodesAreVisitedExactlyOnce() async throws {
        let worker = TranslationWorker()
        let words = try (0..<191).map { try word("하나", id: $0) }
        var start = 0
        var ids: [Int] = []
        var lengths: [Int] = []
        while let slice = try await worker.slice(words, startingAt: start, page: "ko") {
            lengths.append(slice.range.count)
            ids += try XCTUnwrap(slice.groups["ko"]).map(\.id)
            XCTAssertEqual(slice.characters, 2 * slice.range.count)
            XCTAssertEqual(slice.parts, slice.range.count)
            start = slice.range.upperBound
        }
        XCTAssertEqual(lengths, [24, 160, 7])
        XCTAssertEqual(ids, Array(words.indices))
    }

    func testOversizedNodeMakesProgressWithoutSplittingItsText() async throws {
        let words = try [word(String(repeating: "여", count: 3_100)), word("next", id: 2)]
        let first = try await TranslationWorker().slice(words, startingAt: 0, page: "ko")
        XCTAssertEqual(first?.range, 0..<1)
        XCTAssertEqual(first?.characters, 3_100)
    }

    func testFirstPassPreservesBoundariesAndReusesRepeatedText() async throws {
        let worker = TranslationWorker()
        let session = Session()
        let phrase = try XCTUnwrap(TranslationUnit(id: 1, parts: ["a", "b"], gaps: [false, true], fixed: [false, false]))
        let result = try await worker.translate([phrase, phrase], language: "fr", with: session)
        XCTAssertEqual(result.pieces, [["A", "B"], ["A", "B"]])
        XCTAssertEqual(result.requests, 1)
        XCTAssertEqual(result.sent, 1)
        XCTAssertEqual(result.cached, 1)
        XCTAssertEqual(result.unjoined, 0)
        let again = try await worker.translate([phrase], language: "fr", with: session)
        XCTAssertEqual(again.requests, 0)
        XCTAssertEqual(again.cached, 1)
    }

    func testLostBoundariesRetryOnlyWritableTextInOriginalOrder() async throws {
        let session = Session(.loseBoundary)
        let phrase = try XCTUnwrap(TranslationUnit(id: 2, parts: ["a", "var", "b"],
                                                   gaps: [false, true, true], fixed: [false, true, false]))
        let result = try await TranslationWorker().translate([phrase, word("a")], language: "fr", with: session)
        XCTAssertEqual(result.pieces, [["A", "var", "B"], ["A"]])
        XCTAssertEqual(result.unjoined, 1)
        XCTAssertEqual(result.requests, 2)
        XCTAssertEqual(result.sent, 3)
        XCTAssertEqual(result.cached, 1)
        let calls = await session.calls
        XCTAssertEqual(calls.last, ["b"])
    }

    func testNoCacheSharingAcrossLanguagesOrConcurrentRuns() async throws {
        let a = TranslationWorker(), b = TranslationWorker()
        let session = Session()
        let units = try [word("chat")]
        async let first = a.translate(units, language: "fr", with: session)
        async let second = b.translate(units, language: "fr", with: session)
        let both = try await [first, second]
        XCTAssertEqual(both.map(\.sent), [1, 1])
        let third = try await a.translate(units, language: "en", with: session)
        XCTAssertEqual(third.sent, 1)
        let calls = await session.calls
        XCTAssertEqual(calls.count, 3)
    }

    func testCancelledSessionCannotPoisonTheNextBatch() async throws {
        let worker = TranslationWorker()
        let units = try [word("chien")]
        let cancelled = Task { try await worker.translate(units, language: "fr", with: Session(.cancel)) }
        do {
            _ = try await cancelled.value
            XCTFail("The late result was accepted")
        } catch is CancellationError {}
        let retried = try await worker.translate(units, language: "fr", with: Session())
        XCTAssertEqual(retried.pieces, [["CHIEN"]])
        XCTAssertEqual(retried.sent, 1)
    }
}
