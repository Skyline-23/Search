import XCTest
@testable import DevToolsFull

final class ConsoleSyntaxTests: XCTestCase {
    @MainActor
    func testInspectorTeardownReleasesItsParserEvenWithAnotherConsoleOpen() {
        let host = DeveloperTools(defaults: DevMemoryDefaults(), owner: nil)
        let first = host.console(isPrivate: false)
        weak var closed: DeveloperConsoleSyntax?
        autoreleasepool {
            let other = host.console(isPrivate: true)
            closed = other.syntax
            XCTAssertFalse(first.syntax === other.syntax)
            XCTAssertTrue(other.syntax.prepare("await value", paused: false).awaited)
        }
        XCTAssertNil(closed)
        XCTAssertEqual(first.syntax.prepare("{a: 1}", paused: false).expression, "({a: 1}\n)")
    }

    @MainActor
    func testErrorsAndPauseStateDoNotLeakIntoTheNextCommand() {
        let syntax = DeveloperConsoleSyntax()
        XCTAssertEqual(syntax.prepare("await (", paused: false), .init(expression: "await ("))
        XCTAssertEqual(syntax.prepare("await x", paused: true), .init(expression: "await x"))
        let prepared = syntax.prepare("const x = await task()\nx", paused: false)
        XCTAssertTrue(prepared.awaited)
        XCTAssertTrue(prepared.expression.contains("globalThis.x = await task()"))
        XCTAssertTrue(prepared.expression.contains("return (\nx\n)"))
    }
}
