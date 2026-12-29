import XCTest
@testable import DevToolsFull

final class SourceMapRulesTests: XCTestCase {
    /// The first generated line alternates between two sources, the second
    /// continues the second source. A script's column offset applies only once.
    private func map() throws -> DeveloperSourceMap {
        try DeveloperSourceMap(json: [
            "version": 3, "sources": ["lib.js", "app.js"],
            "ignoreList": [0], "mappings": "AAAA,ECAA;AAAA"
        ], base: "https://a.test/bundle.js")
    }

    func testPatternsManualRulesAndMapMetadataUseTheSamePositions() throws {
        let map = try map()
        let rules = DeveloperSourceMapRules(thirdParty: true, listed: [], patterns: [])
        XCTAssertEqual(try rules.blackbox(map, line: 5, column: 8), .ranges([5, 8, 5, 10]))
        let manual = DeveloperSourceMapRules(thirdParty: false, listed: ["https://a.test/app.js?v=2"], patterns: [])
        XCTAssertEqual(try manual.blackbox(map, line: 5, column: 8), .ranges([5, 10, Int(Int32.max), Int(Int32.max)]))
        let all = DeveloperSourceMapRules(thirdParty: true, listed: [], patterns: [try NSRegularExpression(pattern: "app")])
        XCTAssertEqual(try all.blackbox(map, line: 5, column: 8), .whole)
        let off = DeveloperSourceMapRules(thirdParty: false, listed: [], patterns: [])
        XCTAssertNil(try off.blackbox(map, line: 5, column: 8))
    }

    @MainActor
    func testSettingsChangedDuringDecodeReplacementAndNavigationDiscardOldWork() async throws {
        let debugger = DeveloperDebugger(defaults: DevMemoryDefaults(), mapQueue: .init())
        let url = "https://a.test/bundle.js"
        let map = try map()
        let old = debugger.mapRules
        XCTAssertTrue(debugger.addIgnorePattern("app"))
        func attach() {
            debugger.scriptMapLoaded(url: url, map: map, startLine: 0, startColumn: 0,
                                     rules: old, blackbox: .ranges([0, 0, 0, 2]))
        }
        attach()
        await debugger.settled()
        XCTAssertTrue(debugger.isIgnored(url))
        debugger.ignoreThirdParty = false
        debugger.ignoreThirdParty = true
        debugger.ignoreThirdParty = false
        await debugger.settled()
        XCTAssertFalse(debugger.isIgnored(url))

        debugger.ignoreThirdParty = true
        let rules = debugger.mapRules
        let unmapped = try DeveloperSourceMap(json: [
            "version": 3, "sources": ["first.js"], "mappings": "AAAA"
        ], base: url)
        debugger.scriptMapLoaded(url: url, map: unmapped, startLine: 0, startColumn: 0,
                                 rules: rules, blackbox: nil)
        await debugger.settled()
        XCTAssertFalse(debugger.isIgnored(url))
        attach()
        debugger.handle("Page.frameNavigated", params: ["frame": ["id": "next"]], targetID: nil)
        await debugger.settled()
        XCTAssertFalse(debugger.isIgnored(url))
        attach()
        debugger.stopIgnoreLists()
        await debugger.settled()
        XCTAssertFalse(debugger.isIgnored(url))
    }
}
