import XCTest
@testable import DevToolsFull

final class DebuggerStoreTests: XCTestCase {
    @MainActor
    func testWatchExpressionsAndIgnoreSettingsComeFromOneStore() {
        let left = DevMemoryDefaults()
        left.set(["first", "second"], forKey: DeveloperDebugger.watchesKey)
        let debugger = DeveloperDebugger(defaults: left, mapQueue: DeveloperSourceMapQueue())
        debugger.ignoreAnonymous = true
        let right = DeveloperDebugger(defaults: DevMemoryDefaults(), mapQueue: DeveloperSourceMapQueue())
        XCTAssertTrue(right.watches.isEmpty)
        XCTAssertFalse(right.ignoreAnonymous)
        let restored = DeveloperDebugger(defaults: left, mapQueue: DeveloperSourceMapQueue())
        XCTAssertEqual(restored.watches.map(\.expression), ["first", "second"])
        XCTAssertTrue(restored.ignoreAnonymous)
    }
}
