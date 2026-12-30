import Foundation

// Typos in the address field: a word with a letter wrong, missing or
// swapped still finds what it meant (#762). Only a fallback, ranked below
// exact matches.
//
// Keep exact search and ASCII typos on bytes: this runs over the whole
// history on every key, and String's own search was several times slower.

public enum Fuzzy {
    /// Prepared once per query. One letter can span several UTF-8 bytes,
    /// and swapping two such letters still costs just one edit.
    public struct Word: Sendable {
        let bytes: [UInt8]
        let letters: [Character]?
        let skipASCIIFields: Bool

        var allowsTypo: Bool { (letters?.count ?? bytes.count) >= 4 }

        public init(_ bytes: [UInt8]) {
            self.bytes = bytes
            letters = bytes.contains { $0 >= 0x80 } ? Array(String(decoding: bytes, as: UTF8.self)) : nil
            // Even a transposition must include the first letter. A non-ASCII
            // spelling can still equal an ASCII letter (e.g. K and K).
            if let letters, letters.count >= 4, !letters[0].isASCII {
                skipASCIIFields = !letters[1].isASCII
                    || String(letters[0]).decomposedStringWithCanonicalMapping.utf8.contains { $0 >= 0x80 }
            } else {
                skipASCIIFields = false
            }
        }
    }

    /// 1 if every word is in `text` as typed, 0 if one needed a typo
    /// forgiven, nil if one isn't there. Both are lowercased.
    public static func match(_ typed: [Word], in text: String, exactOnly: Bool = false) -> Int? {
        var text = text
        return text.withUTF8 { text in
            var slipped = false
            for word in typed where !contains(text, word.bytes) {
                guard !exactOnly, nearly(word, in: text) else { return nil }
                slipped = true
            }
            return slipped ? 0 : 1
        }
    }

    /// Whether a word in `text` starts with `typed`, allowing one typo, or
    /// two in long words. None under four letters, where a guess is noise.
    public static func nearly(_ typed: [UInt8], in text: String) -> Bool {
        var text = text
        return text.withUTF8 { nearly(Word(typed), in: $0) }
    }

    /// "dwn" for downloads: the letters in order, starting with the first.
    public static func abbreviates(_ typed: some StringProtocol, _ word: some StringProtocol) -> Bool {
        guard let first = typed.first, word.first == first else { return false }
        var rest = typed.dropFirst()[...]
        for letter in word.dropFirst() where letter == rest.first { rest = rest.dropFirst() }
        return rest.isEmpty
    }

    static func contains(_ text: UnsafeBufferPointer<UInt8>, _ word: [UInt8]) -> Bool {
        word.withUnsafeBytes { memmem(text.baseAddress, text.count, $0.baseAddress, $0.count) != nil }
    }

    /// Whether `word` starts a word of `text`: "api" in "team/api", not "rapid".
    static func startsWord(_ word: [UInt8], in text: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let base = text.baseAddress, !word.isEmpty, text.count >= word.count else { return false }
        let anywhere = !inWord(word[0])
        return word.withUnsafeBytes { word in
            var from = 0
            while from < text.count, let hit = memmem(base + from, text.count - from, word.baseAddress, word.count) {
                let at = UnsafeRawPointer(base).distance(to: hit)
                if anywhere || at == 0 || !inWord(text[at - 1]) { return true }
                from = at + 1
            }
            return false
        }
    }

    /// Letters and digits, and anything outside ASCII.
    private static func inWord(_ byte: UInt8) -> Bool {
        byte >= 0x80 || (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func nearly(_ word: Word, in text: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let letters = word.letters else {
            return nearly(word.bytes, in: text, inWord: inWord)
        }
        guard letters.count >= 4 else { return false }
        // Skip whole ASCII fields (usually the URL) only when a match
        // requires non-ASCII text. Keep the bordering spaces so combining
        // marks stay attached.
        var range = text.indices
        if word.skipASCIIFields {
            guard let first = text.firstIndex(where: { $0 >= 0x80 }),
                  let last = text.lastIndex(where: { $0 >= 0x80 }) else { return false }
            let start = text[..<first].lastIndex(of: 0x20) ?? 0
            let end = text[last...].firstIndex(of: 0x20).map { $0 + 1 } ?? text.count
            range = start..<end
        }
        let source = String(decoding: text[range], as: UTF8.self)
        // Even a swap needs the first letter. Compare Characters here:
        // the same letter can have different UTF-8 spellings.
        guard source.contains(letters[0]) else { return false }
        let characters = Array(source)
        return characters.withUnsafeBufferPointer { buffer in
            nearly(letters, in: buffer) { $0.isLetter || $0.isNumber }
        }
    }

    /// At most one edit can change the first mismatch. Try dropping
    /// either letter, replacing it or swapping adjacent letters. We match
    /// a prefix, so the rest of the candidate word can always follow.
    private static func withinOneEdit<Letter: Equatable>(_ typed: [Letter], _ word: UnsafeBufferPointer<Letter>) -> Bool {
        var i = 0
        while i < typed.count, i < word.count, typed[i] == word[i] { i += 1 }
        // The caller already requires at least typed.count - 1 letters.
        if i == typed.count || i == word.count { return true }

        func matches(_ from: Int, _ start: Int) -> Bool {
            guard word.count - start >= typed.count - from else { return false }
            for offset in 0..<(typed.count - from) where typed[from + offset] != word[start + offset] {
                return false
            }
            return true
        }

        if matches(i + 1, i + 1) || matches(i + 1, i) || matches(i, i + 1) { return true }
        return i + 1 < typed.count && i + 1 < word.count
            && typed[i] == word[i + 1] && typed[i + 1] == word[i] && matches(i + 2, i + 2)
    }

    private static func nearly<Letter: Equatable>(_ typed: [Letter], in text: UnsafeBufferPointer<Letter>,
                                                   inWord: (Letter) -> Bool) -> Bool {
        let allowed = typed.count < 4 ? 0 : typed.count < 8 ? 1 : 2
        guard allowed > 0 else { return false }
        // Edit distance to the start of each word, where swapping two
        // letters counts as one. Rows are reused across words.
        let width = typed.count + allowed + 1
        // Made at the first word worth measuring: most texts have none, and
        // this runs for every page in the history on every key.
        var before: [Int] = []
        var above: [Int] = []
        var row: [Int] = []
        var start = 0
        while start < text.count {
            guard inWord(text[start]) else { start += 1; continue }
            var end = start
            while end < text.count, inWord(text[end]) { end += 1 }
            defer { start = end }
            let word = UnsafeBufferPointer(rebasing: text[start..<end])
            // People rarely get the first letter wrong, so require it (or a
            // swap with the second). This skips most words cheaply.
            guard word.count >= 2, word.count >= typed.count - allowed,
                  word[0] == typed[0] || (word[0] == typed[1] && word[1] == typed[0])
            else { continue }
            if allowed == 1 {
                if withinOneEdit(typed, word) { return true }
                continue
            }
            if row.isEmpty {
                before = [Int](repeating: 0, count: width)
                above = before
                row = before
            }
            let columns = min(word.count, width - 1)
            for j in 0...columns { above[j] = j }
            var far = false
            for i in 1...typed.count {
                row[0] = i
                var least = i
                // A length difference alone costs that many edits. Only
                // visit the band that can still match. Fence off both
                // edges since the reused rows can hold an earlier word.
                let low = max(1, i - allowed), high = min(columns, i + allowed)
                if low > 1 { row[low - 1] = allowed + 1 }
                if high < columns { row[high + 1] = allowed + 1 }
                for j in low...high {
                    var best = min(above[j] + 1, row[j - 1] + 1, above[j - 1] + (typed[i - 1] == word[j - 1] ? 0 : 1))
                    if i > 1, j > 1, typed[i - 1] == word[j - 2], typed[i - 2] == word[j - 1] {
                        best = min(best, before[j - 2] + 1)
                    }
                    row[j] = best
                    least = min(least, best)
                }
                // Already too many typos.
                if least > allowed { far = true; break }
                (before, above, row) = (above, row, before)
            }
            if !far, above[(typed.count - allowed)...columns].contains(where: { $0 <= allowed }) { return true }
        }
        return false
    }
}
