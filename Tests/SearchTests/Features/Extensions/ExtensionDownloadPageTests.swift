import AppKit
import WebKit
import XCTest
@testable import Search

/// An extension's downloads.download never goes through a private tab.
@available(macOS 15.4, *)
@MainActor
final class ExtensionDownloadPageTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testAPrivateTabInFrontIsPassedOver() {
        let shy = Tab(services: testWindows.pageServices, shy: true), plain = Tab(services: testWindows.pageServices)
        _ = shy.web
        _ = plain.web
        XCTAssertTrue(ExtensionShims.downloadPage(active: shy, tabs: [shy, plain]) === plain.built)
        XCTAssertTrue(ExtensionShims.downloadPage(active: plain, tabs: [shy, plain]) === plain.built)
        XCTAssertNil(ExtensionShims.downloadPage(active: shy, tabs: [shy]))
    }
}
