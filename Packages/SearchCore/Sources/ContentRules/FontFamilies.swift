import Foundation

public enum FontFamilies {
    /// The font families a style names, lowercased: every name in a value
    /// whose property says font (font-family, font, --body-font…).
    public static func named(in css: String) -> Set<String> {
        let plain = css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: " ", options: .regularExpression)
        var found: Set<String> = []
        guard let values = try? NSRegularExpression(pattern: #"[\w-]*font[\w-]*\s*:\s*([^;}]+)"#, options: .caseInsensitive) else { return [] }
        for match in values.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard let range = Range(match.range(at: 1), in: plain) else { continue }
            for part in plain[range].split(separator: ",") {
                var name = part.replacingOccurrences(of: "!important", with: "", options: .caseInsensitive)
                // The shorthand's first name has a size and more before it:
                // italic 14px/1.5 "Name", or 14px Name.
                if let quote = name.firstIndex(where: { $0 == "\"" || $0 == "'" }) {
                    name = String(name[name.index(after: quote)...].prefix { $0 != name[quote] })
                } else if let size = name.range(of: #"^.*\d[\w.%]*(\s*/\s*[\w.%]+)?\s+"#, options: .regularExpression) {
                    // Both ways: a family may end in a figure of its own.
                    found.insert(trimmed(name))
                    name.removeSubrange(size)
                }
                found.insert(trimmed(name))
            }
        }
        found.remove("")
        return found
    }

    private static func trimmed(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
