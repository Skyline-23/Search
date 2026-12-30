import TransientPreferences
import XCTest
@testable import Search

/// Small windows for links are on for a new install and stay off for one
/// from before (Preferences.settleLittleLinks), each with its own settings in memory.
final class LittleLinksDefaultTests: XCTestCase {
    private var store: UserDefaults = MemoryDefaults()
    private var little: Bool? { store.object(forKey: Preferences.littleKey) as? Bool }

    func testANewInstallGetsSmallWindows() {
        Preferences.settleLittleLinks(in: store)
        XCTAssertEqual(little, true)
    }

    func testAnInstallFromBeforeKeepsThemOff() {
        for key in ["welcomed", "glyph", "passkeys.for", "passkeys.entitled"] {
            store = MemoryDefaults()
            store.set(key == "glyph" ? "letters" as Any : true as Any, forKey: key)
            Preferences.settleLittleLinks(in: store)
            XCTAssertEqual(little, false, "an install with \(key) written")
        }
    }

    func testAChoiceMadeStands() {
        store.set(true, forKey: "welcomed")
        store.set(true, forKey: Preferences.littleKey)
        Preferences.settleLittleLinks(in: store)
        XCTAssertEqual(little, true)

        store = MemoryDefaults()
        store.set(false, forKey: Preferences.littleKey)
        Preferences.settleLittleLinks(in: store)
        XCTAssertEqual(little, false)
    }

    /// The second launch of a new install finds the lines the first one
    /// wrote, and still has small windows on.
    func testSettledOnceForANewInstall() {
        Preferences.settleLittleLinks(in: store)
        store.set(true, forKey: "welcomed")
        store.set(false, forKey: "passkeys.for")
        Preferences.settleLittleLinks(in: store)
        XCTAssertEqual(little, true)
    }
}
