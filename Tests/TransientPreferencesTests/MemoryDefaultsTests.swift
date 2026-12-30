import Foundation
import TransientPreferences
import XCTest

final class MemoryDefaultsTests: XCTestCase {
    func testOnlyExplicitValuesBelongToTheInstance() {
        let first: UserDefaults = MemoryDefaults()
        let second: UserDefaults = MemoryDefaults()
        let key = "isolated-\(UUID())"
        first.set(true, forKey: key)
        XCTAssertTrue(first.bool(forKey: key))
        XCTAssertNil(second.object(forKey: key))
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
        XCTAssertEqual(first.dictionaryRepresentation().count, 1)
        first.removeObject(forKey: key)
        XCTAssertTrue(first.dictionaryRepresentation().isEmpty)
    }

    func testRegistrationIsLocalAndReappearsWhenAnOverrideIsRemoved() {
        let first: UserDefaults = MemoryDefaults()
        let second: UserDefaults = MemoryDefaults()
        let key = "theme"
        first.register(defaults: [key: "system"])
        first.set("light", forKey: key)
        first.register(defaults: [key: "dark"])
        XCTAssertEqual(first.string(forKey: key), "light")
        first.set(nil as Any?, forKey: key)
        XCTAssertEqual(first.string(forKey: key), "dark")
        XCTAssertEqual(first.dictionaryRepresentation() as? [String: String], [key: "dark"])
        XCTAssertNil(second.object(forKey: key))
    }

    func testTypedPreferencesRoundTripWithoutASuite() throws {
        let store: UserDefaults = MemoryDefaults()
        let folder = URL(fileURLWithPath: "/tmp/Example Folder")
        store.set(folder, forKey: "folder")
        store.set(Float(0.5), forKey: "contrast")
        store.set(1.25, forKey: "zoom")
        store.set(5, forKey: "count")
        store.set(["work", "personal"], forKey: "order")
        store.set(["work": 3], forKey: "tabs")
        store.set(Data([1, 2]), forKey: "session")
        XCTAssertEqual(store.url(forKey: "folder"), folder)
        XCTAssertEqual(store.float(forKey: "contrast"), 0.5)
        XCTAssertEqual(store.double(forKey: "zoom"), 1.25)
        XCTAssertEqual(store.integer(forKey: "count"), 5)
        XCTAssertEqual(store.array(forKey: "order") as? [String], store.stringArray(forKey: "order"))
        XCTAssertEqual(store.stringArray(forKey: "order"), ["work", "personal"])
        XCTAssertEqual(store.dictionary(forKey: "tabs") as? [String: Int], ["work": 3])
        XCTAssertEqual(store.data(forKey: "session"), Data([1, 2]))
        store.set(nil as URL?, forKey: "folder")
        XCTAssertNil(store.url(forKey: "folder"))
    }

    func testNoNamedPersistentDomainIsExposed() {
        let store: UserDefaults = MemoryDefaults()
        let domain = "fixture-\(UUID())"
        store.setPersistentDomain(["blocked": true], forName: domain)
        XCTAssertNil(store.persistentDomain(forName: domain))
        XCTAssertNil(store.object(forKey: "blocked"))
        XCTAssertTrue(store.synchronize())
    }
}
