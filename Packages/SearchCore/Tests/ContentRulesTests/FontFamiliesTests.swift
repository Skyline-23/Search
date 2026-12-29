import ContentRules
import XCTest

final class FontFamiliesTests: XCTestCase {
    func testTheNamesAStyleGives() {
        XCTAssertEqual(FontFamilies.named(in: "body { color: red }"), [])
        let names = FontFamilies.named(in: """
            /* font-family: Commented */
            body { font-family: "Berkeley Mono", Söhne, monospace !important }
            h1 { font: italic 600 14px/1.5 'Departure Mono', serif; color: Nothere }
            h2 { font: 14px Input } :root { --code-font: "Mono Lisa" }
            """)
        for name in ["berkeley mono", "söhne", "monospace", "departure mono", "input", "mono lisa"] {
            XCTAssertTrue(names.contains(name), "\(name) in \(names)")
        }
        XCTAssertFalse(names.contains("commented"))
        XCTAssertFalse(names.contains("nothere"))
    }
}
