import Combine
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

    @MainActor
    func testReusedCheckboxOnlyChangesItsCurrentDebuggerAndUsesFreshSelection() {
        typealias Item = DeveloperDebugger.EventBreakpoint
        let first = Item(type: "listener", eventName: "click", title: "Click")
        let second = Item(type: "listener", eventName: "input", title: "Input")
        let unhandled = Item(type: "instrumentation", eventName: nil, title: "Unavailable", available: false)
        let left = DeveloperDebugger(defaults: DevMemoryDefaults(), mapQueue: DeveloperSourceMapQueue())
        let right = DeveloperDebugger(defaults: DevMemoryDefaults(), mapQueue: DeveloperSourceMapQueue())
        let a = PassthroughSubject<[Item], Never>()
        let b = PassthroughSubject<[Item], Never>()
        let old = a.sink { left.toggleEventBreakpoints($0) }
        let current = b.sink { right.toggleEventBreakpoints($0) }
        defer { old.cancel(); current.cancel() }

        let row = DeveloperMixedCheckbox(title: "Left", state: .off, items: [first], toggles: a)
        let target = row.makeCoordinator()
        target.click()
        XCTAssertEqual(left.eventBreakpoints, [first.id])
        XCTAssertTrue(right.eventBreakpoints.isEmpty)

        right.setEventBreakpoint(second, true)
        target.checkbox = DeveloperMixedCheckbox(title: "Right", state: .mixed,
                                                items: [first, second, unhandled], toggles: b)
        target.click()
        XCTAssertEqual(right.eventBreakpoints, [first.id, second.id])
        target.click()
        XCTAssertTrue(right.eventBreakpoints.isEmpty)
        XCTAssertEqual(left.eventBreakpoints, [first.id])
        current.cancel()
        target.click()
        XCTAssertTrue(right.eventBreakpoints.isEmpty)
    }
}
