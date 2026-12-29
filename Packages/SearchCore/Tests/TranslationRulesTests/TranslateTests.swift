import TranslationRules
import XCTest

/// Translate Page's sentence marks and language checks:
/// pure functions, no page and no translator.
final class TranslateTests: XCTestCase {
    func testJoinedMarksEachPartButTheFirst() {
        XCTAssertEqual(TranslationSegments.joined(["Visit", "the museum", "today."], gaps: [false, true, true]),
                       "Visit [1]the museum [2]today.")
        XCTAssertEqual(TranslationSegments.joined(["un", "deux"], gaps: [false, false]), "un[1]deux")
        XCTAssertEqual(TranslationSegments.joined(["seul"], gaps: [false]), "seul")
    }

    func testJoinedRefusesTextThatLooksLikeAMark() {
        XCTAssertNil(TranslationSegments.joined(["See note", "[3]", "below"], gaps: [false, true, true]))
        XCTAssertNil(TranslationSegments.joined(["Paris[12] is", "big"], gaps: [false, true]))
        XCTAssertNotNil(TranslationSegments.joined(["Paris [a] is", "big"], gaps: [false, true]))
    }

    func testSplitBackIntoPieces() {
        XCTAssertEqual(TranslationSegments.split("Visitez [1]le musée [2]aujourd'hui.", count: 3), ["Visitez", "le musée", "aujourd'hui."])
        XCTAssertEqual(TranslationSegments.split("a[1][2]c", count: 3), ["a", "", "c"])
        XCTAssertEqual(TranslationSegments.split("seul", count: 1), ["seul"])
    }

    func testSplitRefusesLostMovedOrExtraMarks() {
        XCTAssertNil(TranslationSegments.split("Visitez le musée [2]aujourd'hui.", count: 3), "a mark lost")
        XCTAssertNil(TranslationSegments.split("Visitez [2]le musée [1]aujourd'hui.", count: 3), "out of order")
        XCTAssertNil(TranslationSegments.split("Visitez [1]le [1]musée [2]aujourd'hui.", count: 3), "one twice")
        XCTAssertNil(TranslationSegments.split("[1]a[2]b[3]c", count: 3), "one more")
    }

    func testRoundTripThroughAStandIn() {
        let parts = ["Le", "Louvre", "est à", "Paris", "."]
        let gaps = [false, true, true, true, false]
        guard let line = TranslationSegments.joined(parts, gaps: gaps) else { return XCTFail("no line") }
        XCTAssertEqual(TranslationSegments.split("[fr→en] " + line, count: parts.count), ["[fr→en] Le", "Louvre", "est à", "Paris", "."])
    }

    func testBlocksKeepTheirOwnLanguageOnlyWhenClear() {
        let english = "The quick brown fox jumps over the lazy dog while the band plays on the square."
        let german = "Der schnelle braune Fuchs springt über den faulen Hund, während die Kapelle auf dem Platz spielt."
        let short = "OK merci"
        XCTAssertEqual(TranslationLanguage.languages(of: [english, german, short], page: "fr"), ["en", "de", "fr"])
    }

    func testPageLanguageFallsBackToTheLangAttribute() {
        XCTAssertEqual(TranslationLanguage.detect("", hint: "fr-FR").map(TranslationLanguage.code), "fr")
        XCTAssertEqual(TranslationLanguage.detect("Bonjour à tous, voici la page d'accueil du musée du Louvre à Paris.", hint: "en").map(TranslationLanguage.code), "fr")
        XCTAssertNil(TranslationLanguage.detect("", hint: nil))
    }

    func testCodesAndNames() {
        XCTAssertEqual(TranslationLanguage.code(Locale.Language(identifier: "fr-FR")), "fr")
        XCTAssertEqual(TranslationLanguage.code(Locale.Language(identifier: "zh-Hant")), "zh-Hant")
        XCTAssertEqual(TranslationLanguage.name("fr"), "French")
        XCTAssertTrue(TranslationLanguage.same(Locale.Language(identifier: "en-US"), Locale.Language(identifier: "en")))
        XCTAssertFalse(TranslationLanguage.same(Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "zh-Hant")))
    }

    func testMalformedBoundariesCannotIndexOutsideTheSentence() {
        XCTAssertNil(TranslationSegments.joined(["a", "b"], gaps: [true]))
        XCTAssertNil(TranslationSegments.split("a", count: 0))
        XCTAssertNil(TranslationSegments.split("a", count: .min))
    }
}
