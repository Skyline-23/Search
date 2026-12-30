import XCTest
@testable import DevToolsFull

final class DOMPreferenceTests: XCTestCase {
    func testOnlyKnownHighlightsProduceRequestsWithTheCurrentTooltipPreference() throws {
        XCTAssertNil(ShownHighlight.unknown.request(detailed: true))
        let hide = try XCTUnwrap(ShownHighlight.hidden.request(detailed: true))
        XCTAssertEqual(hide.method, "DOM.hideHighlight")
        XCTAssertTrue(hide.parameters.isEmpty)

        let node = try XCTUnwrap(ShownHighlight.node(7, .chrome).request(detailed: false))
        XCTAssertEqual(node.method, "DOM.highlightNode")
        XCTAssertEqual(node.parameters["nodeId"] as? Int, 7)
        let box = try XCTUnwrap(node.parameters["highlightConfig"] as? [String: Any])
        XCTAssertEqual(box["showInfo"] as? Bool, false)

        let matches = try XCTUnwrap(ShownHighlight.selector(".card", .chrome).request(detailed: true))
        XCTAssertEqual(matches.method, "DOM.highlightSelector")
        XCTAssertEqual(matches.parameters["selectorString"] as? String, ".card")
        let tooltip = try XCTUnwrap(matches.parameters["highlightConfig"] as? [String: Any])
        XCTAssertEqual(tooltip["showInfo"] as? Bool, true)
    }

    @MainActor
    func testExpandingADocumentRespectsOnlyItsOwnShadowDOMPreference() {
        let left = DeveloperElementsSettings(defaults: DevMemoryDefaults())
        let right = DeveloperElementsSettings(defaults: DevMemoryDefaults())
        left.defaults.set(true, forKey: DeveloperElementsSettings.userAgentShadowDOMKey)
        let node = ["shadowRoots": [["shadowRootType": "user-agent"], ["shadowRootType": "open"]]]
        func types(_ settings: DeveloperElementsSettings) -> [String] {
            let children = DeveloperToolsSession.extraPayloads(of: node,
                                                              showBrowserNodes: settings.showUserAgentShadowDOM)
            return (children ?? []).compactMap { $0["shadowRootType"] as? String }
        }
        XCTAssertEqual(types(left), ["user-agent", "open"])
        XCTAssertEqual(types(right), ["open"])
        left.defaults.set(false, forKey: DeveloperElementsSettings.userAgentShadowDOMKey)
        XCTAssertEqual(types(left), ["open"])
    }
}
