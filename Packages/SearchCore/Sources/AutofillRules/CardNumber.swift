import Foundation

/// Validate and format a card before it reaches a platform-specific store.
/// The shared library has no account access and holds no card records.
public enum CardBrand: String, Codable, CaseIterable, Sendable {
    case visa, mastercard, amex, discover, diners, jcb, unionpay, maestro, other

    public var name: String {
        switch self {
        case .visa: "Visa"
        case .mastercard: "Mastercard"
        case .amex: "American Express"
        case .discover: "Discover"
        case .diners: "Diners Club"
        case .jcb: "JCB"
        case .unionpay: "UnionPay"
        case .maestro: "Maestro"
        case .other: "Card"
        }
    }

    /// The lengths a number of this brand comes in.
    var lengths: Set<Int> {
        switch self {
        case .visa: [13, 16, 19]
        case .mastercard: [16]
        case .amex: [15]
        case .discover, .jcb, .unionpay: Set(16...19)
        case .diners: Set(14...19)
        case .maestro, .other: Set(12...19)
        }
    }
}

public enum CardNumber {
    /// The digits of what was typed, spaces and dashes taken out; nil for
    /// anything else in it, or too few or too many digits for a card.
    public static func clean(_ text: String) -> String? {
        let allowed = Set("0123456789 -")
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy(allowed.contains) else { return nil }
        let digits = trimmed.filter { $0 != " " && $0 != "-" }
        return (12...19).contains(digits.count) ? digits : nil
    }

    /// The Luhn check every card number carries in its last digit.
    static func luhn(_ digits: String) -> Bool {
        guard (12...19).contains(digits.count) else { return false }
        var sum = 0
        for (at, character) in digits.reversed().enumerated() {
            guard let digit = character.wholeNumberValue, character.isASCII else { return false }
            let doubled = at % 2 == 1 ? digit * 2 : digit
            sum += doubled > 9 ? doubled - 9 : doubled
        }
        return sum % 10 == 0
    }

    /// The brand, from the number's first digits (its IIN range).
    public static func brand(_ digits: String) -> CardBrand {
        func lead(_ count: Int) -> Int? { digits.count >= count ? Int(digits.prefix(count)) : nil }
        if digits.hasPrefix("4") { return .visa }
        if let two = lead(2), two == 34 || two == 37 { return .amex }
        if let four = lead(4), (2221...2720).contains(four) { return .mastercard }
        if let two = lead(2), (51...55).contains(two) { return .mastercard }
        if digits.hasPrefix("6011") || digits.hasPrefix("65") { return .discover }
        if let three = lead(3), (644...649).contains(three) { return .discover }
        if let four = lead(4), (3528...3589).contains(four) { return .jcb }
        if let three = lead(3), (300...305).contains(three) || three == 309 { return .diners }
        if let two = lead(2), two == 36 || two == 38 || two == 39 { return .diners }
        if digits.hasPrefix("62") { return .unionpay }
        if let two = lead(2), [50, 56, 57, 58, 63, 67].contains(two) { return .maestro }
        return .other
    }

    /// A number worth keeping: its digits pass the Luhn check, at a length
    /// its brand comes in.
    public static func valid(_ digits: String) -> Bool {
        luhn(digits) && brand(digits).lengths.contains(digits.count)
    }

    /// Apply the display limit here too, even when a caller has yet to
    /// extract the final digits.
    public static func masked(_ digits: String) -> String { "•••• " + digits.suffix(4) }
}

/// When a card runs out: a month and a four-digit year.
public struct CardExpiry: Equatable, Hashable, Codable, Sendable {
    public let month: Int
    public let year: Int

    public init?(month: Int, year: Int) {
        let full = year < 100 ? 2000 + year : year
        guard (1...12).contains(month), (2000...2099).contains(full) else { return nil }
        self.month = month
        self.year = full
    }

    /// "08/29", "8/2029", "08 / 29", "0829", "082029", "2029-08".
    public static func parse(_ text: String) -> CardExpiry? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(whereSeparator: { !$0.isNumber }).map(String.init)
        if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]) {
            // A year first only when written so: four digits, then a month.
            if parts[0].count == 4 { return CardExpiry(month: b, year: a) }
            guard parts[1].count == 2 || parts[1].count == 4 else { return nil }
            return CardExpiry(month: a, year: b)
        }
        guard parts.count == 1, let only = parts.first else { return nil }
        switch only.count {
        case 3: return CardExpiry(month: Int(only.prefix(1)) ?? 0, year: Int(only.suffix(2)) ?? 0)
        case 4: return CardExpiry(month: Int(only.prefix(2)) ?? 0, year: Int(only.suffix(2)) ?? 0)
        case 6: return CardExpiry(month: Int(only.prefix(2)) ?? 0, year: Int(only.suffix(4)) ?? 0)
        default: return nil
        }
    }

    public var monthText: String { month < 10 ? "0\(month)" : "\(month)" }
    public var yearText: String { "\(year)" }
    /// "08/29".
    public var short: String { monthText + "/" + String(yearText.suffix(2)) }

    /// Past its month's last day.
    public func expired(at now: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        let today = calendar.dateComponents([.year, .month], from: now)
        guard let y = today.year, let m = today.month else { return false }
        return year < y || (year == y && month < m)
    }
}
