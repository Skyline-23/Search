import XCTest
@testable import DevToolsFull

final class DOMPreferenceTests: XCTestCase {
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
