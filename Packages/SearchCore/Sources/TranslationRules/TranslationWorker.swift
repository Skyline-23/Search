import Foundation

/// A session may be backed by a platform translation service. Only text
/// crosses this boundary. WebKit frame identities never leave the caller.
public protocol TextTranslating: Sendable {
    func translate(_ strings: [String]) async throws -> [String]
}

/// A run of inline text or one attribute. Fixed parts provide context but
/// must not be requested separately when a sentence loses its boundaries.
public struct TranslationUnit: Sendable {
    public let id: Int
    let parts: [String]
    let gaps: [Bool]
    let fixed: [Bool]

    public init?(id: Int, parts: [String], gaps: [Bool], fixed: [Bool]) {
        guard !parts.isEmpty, gaps.count == parts.count, fixed.count == parts.count else { return nil }
        self.id = id
        self.parts = parts
        self.gaps = gaps
        self.fixed = fixed
    }

    var plain: String {
        var text = ""
        for (index, part) in parts.enumerated() {
            if index > 0 && gaps[index] { text += " " }
            text += part
        }
        return text
    }
}

/// One worker per translation run. The cache never crosses a page,
/// profile or target language. Preparation and reassembly do not need
/// the main actor, even when the native session itself does.
public actor TranslationWorker {
    public struct Slice: Sendable {
        public let range: Range<Int>
        public let groups: [String: [TranslationUnit]]
        public let characters: Int
        public let parts: Int
    }

    public struct Result: Sendable {
        public let pieces: [[String]]
        public let unjoined: Int
        public let requests: Int
        public let sent: Int
        public let cached: Int
    }

    private var cache: [String: [String: String]] = [:]

    public init() {}

    public func source(of units: [TranslationUnit], hint: String?) throws -> Locale.Language? {
        try Task.checkCancellation()
        var sample = ""
        for unit in units.prefix(400) {
            if !sample.isEmpty { sample += "\n" }
            sample += unit.plain
            if sample.count >= 4000 { break }
        }
        return TranslationLanguage.detect(String(sample.prefix(4000)), hint: hint)
    }

    /// Keep the first trip to the page small for visible text. Stop only
    /// between units so a long sentence cannot stall or split a batch.
    public func slice(_ units: [TranslationUnit], startingAt start: Int, page: String) throws -> Slice? {
        try Task.checkCancellation()
        guard units.indices.contains(start) else { return nil }
        let limit = start == 0 ? 24 : 160
        let budget = start == 0 ? 3000 : 12000
        var texts: [String] = []
        var characters = 0
        var parts = 0
        var end = start
        while end < units.count, texts.count < limit, characters < budget {
            let unit = units[end]
            let text = unit.plain
            texts.append(text)
            characters += text.count
            parts += unit.parts.count
            end += 1
        }
        let languages = TranslationLanguage.languages(of: texts, page: page)
        var groups: [String: [TranslationUnit]] = [:]
        for (unit, language) in zip(units[start..<end], languages) {
            groups[language, default: []].append(unit)
        }
        return Slice(range: start..<end, groups: groups, characters: characters, parts: parts)
    }

    /// Reassemble sentences only when their boundaries survived. Otherwise
    /// fetch just the translatable pieces, reusing either pass's cache.
    public func translate(_ units: [TranslationUnit], language: String, with session: any TextTranslating) async throws -> Result {
        try Task.checkCancellation()
        var wanted: [String] = []
        var joined: [Int: String] = [:]
        for (index, unit) in units.enumerated() {
            if unit.parts.count > 1, let line = TranslationSegments.joined(unit.parts, gaps: unit.gaps) {
                joined[index] = line
                wanted.append(line)
            } else {
                for (part, fixed) in zip(unit.parts, unit.fixed) where !fixed { wanted.append(part) }
            }
        }

        let first = try await fetch(wanted, language: language, with: session)
        var results: [[String]?] = Array(repeating: nil, count: units.count)
        var again: [String] = []
        var unjoined = 0
        for (index, unit) in units.enumerated() {
            guard let line = joined[index] else { continue }
            if let back = cache[language]?[line], let pieces = TranslationSegments.split(back, count: unit.parts.count),
               unit.parts.indices.allSatisfy({ unit.fixed[$0] || !TranslationSegments.letters(unit.parts[$0]) || !pieces[$0].isEmpty }) {
                results[index] = pieces
            } else {
                unjoined += 1
                for (part, fixed) in zip(unit.parts, unit.fixed) where !fixed { again.append(part) }
            }
        }
        let retry = try await fetch(again, language: language, with: session)
        let pieces = units.enumerated().map { index, unit in
            results[index] ?? zip(unit.parts, unit.fixed).map { part, fixed in
                fixed ? part : (cache[language]?[part] ?? part)
            }
        }
        return Result(pieces: pieces, unjoined: unjoined,
                      requests: (first == 0 ? 0 : 1) + (retry == 0 ? 0 : 1),
                      sent: first + retry, cached: wanted.count + again.count - first - retry)
    }

    private func fetch(_ texts: [String], language: String, with session: any TextTranslating) async throws -> Int {
        var seen = Set<String>()
        let missing = texts.filter { cache[language]?[$0] == nil && seen.insert($0).inserted }
        guard !missing.isEmpty else { return 0 }
        try Task.checkCancellation()
        let translated = try await session.translate(missing)
        try Task.checkCancellation()
        for (text, translation) in zip(missing, translated) {
            cache[language, default: [:]][text] = translation
        }
        return missing.count
    }
}
