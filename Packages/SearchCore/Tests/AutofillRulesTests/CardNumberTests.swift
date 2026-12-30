import Foundation
import XCTest
@testable import AutofillRules

/// Published test numbers only. These tests do not open a window or keychain.
final class CardNumberTests: XCTestCase {
    func testLuhnAndBrands() {
        let known: [(String, CardBrand)] = [
            ("4242424242424242", .visa), ("4000056655665556", .visa), ("5555555555554444", .mastercard),
            ("2223003122003222", .mastercard), ("378282246310005", .amex), ("6011111111111117", .discover),
            ("3566002020360505", .jcb), ("30569309025904", .diners), ("6200000000000005", .unionpay),
        ]
        for (number, brand) in known {
            XCTAssertTrue(CardNumber.luhn(number), number)
            XCTAssertEqual(CardNumber.brand(number), brand, number)
            XCTAssertTrue(CardNumber.valid(number), number)
        }
        XCTAssertFalse(CardNumber.luhn("4242424242424241"), "one digit off")
        XCTAssertFalse(CardNumber.valid("37828224631000"), "an Amex number one digit short")
        XCTAssertFalse(CardNumber.luhn("0000"), "too short")
        XCTAssertFalse(CardNumber.luhn("42424242424242424242"), "too long")
    }

    func testCleaningWhatWasTyped() {
        XCTAssertEqual(CardNumber.clean("4242 4242 4242 4242"), "4242424242424242")
        XCTAssertEqual(CardNumber.clean("4242-4242-4242-4242"), "4242424242424242")
        XCTAssertNil(CardNumber.clean("4242 4242 4242 424a"), "a letter is no card")
        XCTAssertNil(CardNumber.clean("4242"), "too few digits")
        XCTAssertNil(CardNumber.clean(""))
        XCTAssertEqual(CardNumber.masked("4242"), "•••• 4242")
        XCTAssertEqual(CardNumber.masked("4242424242424242"), "•••• 4242")
    }

    func testExpiryAsWritten() {
        let august29 = CardExpiry(month: 8, year: 2029)
        for text in ["08/29", "8/2029", "08 / 29", "0829", "082029", "2029-08", "8/29"] {
            XCTAssertEqual(CardExpiry.parse(text), august29, text)
        }
        XCTAssertNil(CardExpiry.parse("13/29"), "no thirteenth month")
        XCTAssertNil(CardExpiry.parse("08/2"))
        XCTAssertNil(CardExpiry.parse("soon"))
        XCTAssertEqual(august29?.short, "08/29")
        let june2026 = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 6, day: 30))!
        XCTAssertFalse(CardExpiry(month: 6, year: 2026)!.expired(at: june2026), "good through its month's last day")
        XCTAssertTrue(CardExpiry(month: 5, year: 2026)!.expired(at: june2026))
    }

    func testStoredBrandAndExpiryKeepTheirWireRepresentation() throws {
        let json = Data(#"{"month":8,"year":2029}"#.utf8)
        let august = try JSONDecoder().decode(CardExpiry.self, from: json)
        XCTAssertEqual(august, CardExpiry(month: 8, year: 29))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: JSONEncoder().encode(august)) as? [String: Int],
                       ["month": 8, "year": 2029])
        XCTAssertEqual(try JSONDecoder().decode(CardBrand.self, from: Data(#""mastercard""#.utf8)), .mastercard)
        XCTAssertEqual(try JSONEncoder().encode(CardBrand.visa), Data(#""visa""#.utf8))
    }
}
