import Combine
import ContentRules
import XCTest
@testable import Search

/// Darken pages that stay light leaves Google's editors (Docs, Sheets,
/// Slides, all on docs.google.com) as Google made them unless ⇧⌘D darkens
/// the site: darkened, Sheets refused to edit a cell (#2196). On the model
/// only: no page is loaded.
@MainActor
final class DuskGoogleEditorsTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private lazy var dusk = Dusk(settings: isolatedSettings(), enabled: Just(true).eraseToAnyPublisher())
    private var appearance: NSAppearance?

    func testTwoPagesCanAskForDifferentGlassSettingsWithoutChangingEachOther() throws {
        // The trailing site configuration is a JSON object with arbitrary key order.
        func engine(_ script: String) throws -> String {
            let call = try XCTUnwrap(script.range(of: ")({", options: .backwards))
            return String(script[..<call.lowerBound])
        }
        let whole = dusk.forced(for: "page.example", true, onGlass: false)
        let glass = dusk.forced(for: "page.example", true, onGlass: true)
        XCTAssertTrue(whole.contains(DuskColours.glassSlot))
        XCTAssertFalse(glass.contains(DuskColours.glassSlot))
        XCTAssertEqual(try engine(glass), try engine(whole).replacingOccurrences(of: DuskColours.glassSlot, with: "true"))
        XCTAssertEqual(try engine(whole), try engine(dusk.forced(for: "page.example", true, onGlass: false)))
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        appearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    override func tearDown() async throws {
        NSApp.appearance = appearance
    }

    func testGoogleEditorsLeftAlone() throws {
        _ = NSApplication.shared
        try XCTSkipUnless(Dusk.frameIsDark, "needs a dark frame")
        XCTAssertTrue(Dusk.leftAlone("docs.google.com"))
        XCTAssertFalse(Dusk.leftAlone("example.org"))
        XCTAssertFalse(Dusk.leftAlone("google.com"))

        // Never measured, never darkened, not even as a private tab's page
        // seen light.
        XCTAssertFalse(dusk.unsure("docs.google.com"))
        XCTAssertFalse(dusk.wanted("docs.google.com"))
        XCTAssertNil(dusk.script(for: "docs.google.com", onGlass: false))
        XCTAssertNil(dusk.script(for: "docs.google.com", light: true, onGlass: false))

        // Any other site is still looked at, and darkened once seen light.
        XCTAssertTrue(dusk.unsure("example.org"))
        XCTAssertNotNil(dusk.script(for: "example.org", light: true, onGlass: false))
    }

    func testShiftCommandDStillDarkensThem() throws {
        _ = NSApplication.shared
        try XCTSkipUnless(Dusk.frameIsDark, "needs a dark frame")
        dusk.choose(true, for: "docs.google.com", native: nil)
        XCTAssertTrue(dusk.wanted("docs.google.com"), "⇧⌘D darkens the editors when asked")
        XCTAssertNotNil(dusk.script(for: "docs.google.com", onGlass: false))
        dusk.choose(false, for: "docs.google.com", native: nil)
        XCTAssertFalse(dusk.wanted("docs.google.com"), "and lets them go again")
        XCTAssertNil(dusk.sites["docs.google.com"], "back to what is built in, nothing kept")
    }
}
