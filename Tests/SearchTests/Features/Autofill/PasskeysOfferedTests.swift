import Combine
import WebKit
import XCTest
@testable import Search

@MainActor
final class PasskeysOfferedTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testPermissionIsSharedOnlyUntilThisApplicationsAnswer() {
        final class Prompter: PasskeyPermissionSource {
            var access: PasskeyAccess = .notDetermined
            let answers = PassthroughSubject<Void, Never>()
            var count = 0

            func request() -> AnyPublisher<Void, Never> {
                count += 1
                return answers.first().eraseToAnyPublisher()
            }
        }

        let a = Prompter(), b = Prompter()
        let first = PasskeyPermission(source: a)
        let second = PasskeyPermission(source: b)
        XCTAssertEqual(first.access, .notDetermined)
        XCTAssertEqual(a.count, 0, "showing the state cannot ask")
        var received = [Int]()
        var bag = Set<AnyCancellable>()
        first.ask().sink { received.append(1) }.store(in: &bag)
        first.ask().sink { received.append(2) }.store(in: &bag)
        second.ask().sink { received.append(3) }.store(in: &bag)
        XCTAssertEqual(a.count, 1)
        XCTAssertEqual(b.count, 1)
        b.access = .denied
        b.answers.send(())
        XCTAssertEqual(received, [3])
        a.answers.send(())
        XCTAssertEqual(received.sorted(), [1, 2, 3])
        XCTAssertNil(second.pending(), "a decision in System Settings is final")
        let retry = first.ask().sink { received.append(4) }
        XCTAssertEqual(a.count, 2, "remaining undetermined allows another explicit attempt")
        a.access = .authorized
        a.answers.send(())
        XCTAssertNil(first.pending())
        XCTAssertEqual(received.sorted(), [1, 2, 3, 4])
        withExtendedLifetime(retry) {}
    }

    func testAnotherCopyWritingTheStoreLeavesTheSwitchInCharge() {
        let store = isolatedSettings()
        // Switched on under an unentitled build, as this test build is.
        store.set(true, forKey: "passkeys")
        store.set(false, forKey: "passkeys.for")
        let prefs = isolatedPreferences(store: store)
        let first = Passkeys(offers: prefs.$passkeys.eraseToAnyPublisher(), permission: PasskeyPermission(source: nil), securityKeys: false)
        store.set(false, forKey: "passkeys")
        let reloaded = isolatedPreferences(store: store)
        let second = Passkeys(offers: reloaded.$passkeys.eraseToAnyPublisher(), permission: PasskeyPermission(source: nil), securityKeys: false)
        XCTAssertTrue(first.offersPasskeys)
        XCTAssertFalse(second.offersPasskeys)
        prefs.passkeys = false
        XCTAssertFalse(first.offersPasskeys)
        reloaded.passkeys = true
        XCTAssertTrue(second.offersPasskeys)
        XCTAssertFalse(first.offersPasskeys)
    }

    func testTogglingOnlyRearmsPagesInThatApplication() throws {
        _ = NSApplication.shared
        let one = isolatedWindows { $0.signIn.passkeys = TestPasskeys(securityKeys: true) }
            .makeWindow(record: WindowRecord())
        let two = isolatedWindows { $0.signIn.passkeys = TestPasskeys(securityKeys: false) }
            .makeWindow(record: WindowRecord())
        defer { one.closeAll(); two.closeAll() }
        one.newTab()
        two.newTab()
        let first = try XCTUnwrap(one.tabs.last).web.configuration.userContentController
        let second = try XCTUnwrap(two.tabs.last).web.configuration.userContentController
        func check(_ scripts: WKUserContentController, offers: Bool, securityKeys: Bool) {
            let sources = scripts.userScripts.map(\.source)
            XCTAssertEqual(sources.contains(PasskeyRelay.page), offers)
            XCTAssertEqual(sources.contains(FormRelay.withoutPasskeys), !offers)
            XCTAssertEqual(sources.contains(PasskeyRelay.keysOnly), !offers && securityKeys)
        }
        check(first, offers: false, securityKeys: true)
        check(second, offers: false, securityKeys: false)
        one.prefs.passkeys = true
        check(first, offers: true, securityKeys: true)
        check(second, offers: false, securityKeys: false)
        two.prefs.passkeys = true
        one.prefs.passkeys = false
        check(first, offers: false, securityKeys: true)
        check(second, offers: true, securityKeys: false)
    }
}
