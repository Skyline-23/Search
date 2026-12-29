import Foundation

/// A snapshot of the debugger's settings. Evaluating it touches every
/// generated mapping, so it belongs on the same queue as decoding the map.
struct DeveloperSourceMapRules: Sendable, Equatable {
    enum Blackbox: Sendable, Equatable {
        case whole
        case ranges([Int])
    }

    let thirdParty: Bool
    let listed: Set<String>
    let patterns: [NSRegularExpression]

    func blackbox(_ map: DeveloperSourceMap, line: Int, column: Int) throws -> Blackbox? {
        try Task.checkCancellation()
        var ignored = thirdParty ? map.ignoredSources : []
        if !listed.isEmpty || !patterns.isEmpty {
            for (index, url) in map.sources.enumerated() where !ignored.contains(index) {
                try Task.checkCancellation()
                if listed.contains(where: { DeveloperDebugger.sameScript($0, url) }) || matches(url) {
                    ignored.insert(index)
                }
            }
        }
        guard !ignored.isEmpty else { return nil }
        if ignored.count == map.sources.count { return .whole }
        let ranges = try map.generatedRanges(of: ignored, line: line, column: column)
        return ranges.isEmpty ? nil : .ranges(ranges)
    }

    func matches(_ url: String) -> Bool {
        guard !url.isEmpty else { return false }
        let range = NSRange(url.startIndex..., in: url)
        return patterns.contains { $0.firstMatch(in: url, range: range) != nil }
    }
}
