import HistorySearch
import XCTest

final class FuzzyTests: XCTestCase {
    private func nearly(_ typed: String, _ text: String) -> Bool {
        Fuzzy.nearly(Array(typed.utf8), in: text.lowercased())
    }

    func testTypoLimitsAndSwapsCountLettersAcrossScripts() {
        XCTAssertFalse(nearly("서울", "서운"))
        XCTAssertFalse(nearly("한글날", "한글달"))
        XCTAssertTrue(nearly("대한민국", "대한국민"))
        XCTAssertTrue(nearly("기차시간", "예매・기차간시"))
        XCTAssertTrue(nearly("안녕하세요", "녕안하세요"))
        XCTAssertTrue(nearly("カタカナ", "カカタナ"))
        XCTAssertTrue(nearly("café", "cafe"))
        XCTAssertTrue(nearly("café".decomposedStringWithCanonicalMapping, "cafe"))
        XCTAssertFalse(nearly("대한민국", "대한사회"))
    }

    func testTypoAcrossTitleAndAddressKeepsWordBoundaries() {
        let address = "https://example.org/notes/1234"
        XCTAssertTrue(nearly("대한국민", "대한민국 기사 " + address))
        XCTAssertTrue(nearly("대한국민", address + " " + "한대국민".decomposedStringWithCanonicalMapping))
        XCTAssertFalse(nearly("대한국민", address + " x대한민국"))
        XCTAssertTrue(nearly("école", "archive e\u{301}cloe " + address))
        XCTAssertTrue(nearly("a한글날", address + " a한날글"))
        XCTAssertTrue(nearly("여행ab", "여행ba " + address))
        let query = ["대한국민", "notes"].map { Fuzzy.Word(Array($0.utf8)) }
        XCTAssertEqual(Fuzzy.match(query, in: "대한국민 " + address), 1)
        XCTAssertEqual(Fuzzy.match(query, in: "대한민국 " + address), 0)
        XCTAssertNil(Fuzzy.match(query, in: "대한민국 기사"))
    }

    func testTypoMatchingIgnoresHowAccentsAreSpelled() {
        let address = "https://example.org/notes/1234"
        // Typed decomposed, page precomposed, and the other way round.
        XCTAssertTrue(nearly("e\u{301}cole", "archive écloe " + address))
        XCTAssertTrue(nearly("école", address + " e\u{301}colr"))
        XCTAssertTrue(nearly("n\u{303}andu\u{301}", "ñadnú " + address))
        XCTAssertTrue(nearly("bäcker", address + " ba\u{308}ckr"))
        // A different accent is a different letter, not a match.
        XCTAssertFalse(nearly("école", address + " ècolx"))
        // Japanese and Chinese words, with the address after or before.
        XCTAssertTrue(nearly("日本語です", "日語本です " + address))
        XCTAssertTrue(nearly("かがやく", address + " か\u{3099}かやく".precomposedStringWithCanonicalMapping))
        XCTAssertTrue(nearly("かがやく", address + " かか\u{3099}やく"))
        XCTAssertFalse(nearly("日本語です", address + " 中本語です"))
        // The word must still start a word, not sit inside a Latin one.
        XCTAssertFalse(nearly("école", address + " xécloe"))
    }

    func testAnAccentedInitialSurvivesASwapWithAnASCIILetter() {
        XCTAssertTrue(nearly("école", "docs.test/guide ce\u{301}ole index"))
        XCTAssertTrue(nearly("e\u{301}cole", "célon céole docs.test/footer"))
        XCTAssertFalse(nearly("école", "docs.test/guide ecole"))
        // The Kelvin sign has the same canonical spelling as K. Do not
        // reject this ASCII candidate based on the first UTF-8 byte.
        XCTAssertTrue(Fuzzy.nearly(Array("Kite".utf8), in: "example.test/Kitx"))
    }

    func testASlipFindsTheWordItMeant() {
        XCTAssertTrue(nearly("githb", "GitHub"), "a letter left out")
        XCTAssertTrue(nearly("gihtub", "github.com"), "two letters swapped")
        XCTAssertTrue(nearly("youtbe", "YouTube"))
        XCTAssertTrue(nearly("wikipeida", "wikipedia.org"))
        XCTAssertTrue(nearly("igthub", "github"), "the first two swapped")
        XCTAssertTrue(nearly("documantation", "Swift Documentation"), "two slips in a long word")
    }

    func testTooFarOrTooShortFindsNothing() {
        XCTAssertFalse(nearly("gti", "git"), "under four letters, no slips")
        XCTAssertFalse(nearly("xithub", "github"), "the first letter has to be right")
        XCTAssertFalse(nearly("gthbb", "github"))
        XCTAssertFalse(nearly("hello", "world wide web"))
    }

    func testOneEditCanOnlyAffectTheFirstMismatchOrItsNeighbor() {
        for length in 4...7 {
            let query = String("abcdefg".prefix(length))
            let letters = Array(query)
            for index in 1..<length {
                var missing = letters
                missing.remove(at: index)
                var extra = letters
                extra.insert("x", at: index)
                var wrong = letters
                wrong[index] = "x"
                var swapped = letters
                swapped.swapAt(index - 1, index)
                for candidate in [missing, extra, wrong, swapped] {
                    XCTAssertTrue(nearly(query, "page/" + String(candidate)), "\(query) → \(candidate)")
                }
            }
            XCTAssertTrue(nearly(query, query + "more"))
            XCTAssertFalse(nearly(query, "x" + query))
            XCTAssertFalse(nearly(query, String(query.dropLast(2)) + "xx"))
        }
        XCTAssertTrue(nearly("belle", "the/belge"))
        XCTAssertTrue(nearly("bananaa", "fruit/banana"))
        XCTAssertFalse(nearly("한글입력", "한글타자"))
    }

    func testSlipsAtTheEdgesOfTheDistanceBand() {
        XCTAssertTrue(nearly("abcdefgh", "abefgh"), "two letters left out")
        XCTAssertTrue(nearly("abcdefgh", "a12bcdefgh"), "two extra letters")
        XCTAssertTrue(nearly("abcdefgh", "axxxx a1bcedfgh"), "extra letter and a swap")
        XCTAssertFalse(nearly("abcdefgh", "abcxxx abcxxxzzz abcdxxxx"), "no old row may match")
        let prefix = String(repeating: "x", count: 1024)
        XCTAssertTrue(nearly(prefix + "ab", prefix + "ba"))
        XCTAssertFalse(nearly(prefix + "abc", prefix + "xyz"))
    }

    func testLettersInOrderAbbreviate() {
        XCTAssertTrue(Fuzzy.abbreviates("dwn", "downloads"))
        XCTAssertFalse(Fuzzy.abbreviates("wnd", "downloads"))
        XCTAssertFalse(Fuzzy.abbreviates("dnw", "downloads"))
    }
}
