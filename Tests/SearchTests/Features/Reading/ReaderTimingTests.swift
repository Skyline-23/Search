import MarkdownRendering
import XCTest
@testable import Search

/// Same article and renderer on both paths, without a server or a web view.
/// Queue a marker on the main actor just before asking for the next page.
@MainActor
final class ReaderTimingTests: XCTestCase {
    private struct Sample: Encodable {
        let bytes, iteration: Int
        let path: String
        let elapsedMs, mainWaitMs: Double
    }

    func testRenderingAnArticle() async throws {
        guard let path = ProcessInfo.processInfo.environment["SEARCH_READER_SAMPLES"] else {
            throw XCTSkip("Set SEARCH_READER_SAMPLES to compare article scheduling")
        }
        let base = try XCTUnwrap(URL(string: "https://example.test/guide/part.md"))
        let renderer: any ArticleRendering = ArticleRenderer()
        var samples = [Sample]()
        for count in [20, 400] {
            let text = "# Reading mode\n\n" + (0..<count).map { n in
                """
                ## Step \(n)

                A paragraph with **emphasis**, [a link](next/\(n)) and an example. 한글과 カタカナ.
                - [x] Check the list and `inline code`.
                - [ ] Continue with [the next step](part2).

                """
            }.joined(separator: "\n")
            let expected = Markdown.page(text, base: base)
            for iteration in 0..<10 {
                for direct in [iteration.isMultiple(of: 2), !iteration.isMultiple(of: 2)] {
                    await Task.yield()
                    let start = DispatchTime.now().uptimeNanoseconds
                    let marker = Task { @MainActor in DispatchTime.now().uptimeNanoseconds }
                    let page = direct ? Markdown.page(text, base: base) : await renderer.render(text, base: base)
                    let end = DispatchTime.now().uptimeNanoseconds
                    let available = await marker.value
                    XCTAssertEqual(page, expected)
                    samples.append(Sample(bytes: text.utf8.count, iteration: iteration,
                                          path: direct ? "main" : "actor",
                                          elapsedMs: Double(end - start) / 1e6,
                                          mainWaitMs: Double(available - start) / 1e6))
                }
            }
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
