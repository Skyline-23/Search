import XCTest
@testable import DevToolsFull

final class CSSCatalogTests: XCTestCase {
    @MainActor
    func testOnlyTheSameInspectorHostReusesWebKitPropertyNames() {
        let properties = DeveloperCSSCatalog()
        let first = DeveloperElementsState(properties: properties)
        first.setCatalog([["name": "color", "values": ["blue"]], ["name": "-webkit-transform"]])
        let next = DeveloperElementsState(properties: properties)
        XCTAssertEqual(next.catalog["color"], ["blue"])
        XCTAssertEqual(next.propertyNames, ["color", "-webkit-transform"])
        let other = DeveloperElementsState(properties: .init())
        XCTAssertTrue(other.catalog.isEmpty)
        XCTAssertTrue(other.propertyNames.isEmpty)
    }
}
