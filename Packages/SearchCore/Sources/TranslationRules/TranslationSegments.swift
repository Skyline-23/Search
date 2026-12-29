import Foundation

/// Mark the boundaries of DOM nodes before translation. A translated
/// sentence may only be written back when every boundary survived in order.
public enum TranslationSegments {
    private static func mark(_ index: Int) -> String { "[\(index)]" }
    private static let marks = try! NSRegularExpression(pattern: #"\[\d+\]"#)

    static func letters(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    /// The parts as one sentence, a mark before each but the first; nil when
    /// the text has something that looks like a mark already.
    public static func joined(_ parts: [String], gaps: [Bool]) -> String? {
        guard parts.count == gaps.count else { return nil }
        var out = ""
        for (index, part) in parts.enumerated() {
            let range = NSRange(part.startIndex..., in: part)
            if marks.firstMatch(in: part, range: range) != nil { return nil }
            if index > 0 { out += (gaps[index] ? " " : "") + mark(index) }
            out += part
        }
        return out
    }

    /// A translated sentence cut back into `count` pieces at its marks: each
    /// mark once and in order, and no other, or nil.
    public static func split(_ text: String, count: Int) -> [String]? {
        guard count > 0 else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        let found = marks.matches(in: text, range: range)
        guard found.count == count - 1 else { return nil }
        var pieces: [String] = []
        var rest = text[...]
        for index in 1..<count {
            guard let at = rest.range(of: mark(index)) else { return nil }
            pieces.append(String(rest[..<at.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
            rest = rest[at.upperBound...]
        }
        pieces.append(String(rest).trimmingCharacters(in: .whitespacesAndNewlines))
        return pieces
    }
}
