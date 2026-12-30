import XCTest
import WebKit
@testable import SitePermissions

@MainActor
final class CaptureChoicesTests: XCTestCase {
    func testChoicesForIndividualAndCombinedRequestsStaySeparate() throws {
        let name = "CaptureChoicesTests.\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        let choices = CaptureChoices(settings: settings)
        defer { settings.removePersistentDomain(forName: name) }
        let site = "https://example.test:8443"
        let combinedKey = "capture.\(site)|\(WKMediaCaptureType.cameraAndMicrophone.rawValue)"
        settings.set(false, forKey: combinedKey)
        choices.set(true, for: .camera, origin: site)
        choices.set(true, for: .microphone, origin: site)
        XCTAssertEqual(settings.object(forKey: combinedKey) as? Bool, false)
        XCTAssertTrue(choices.combinedAllowed(origin: site))
        choices.set(nil, for: .camera, origin: site)
        XCTAssertEqual(choices.choice(.camera, origin: site), .ask)
        XCTAssertEqual(choices.choice(.microphone, origin: site), .allow)
        XCTAssertEqual(settings.object(forKey: combinedKey) as? Bool, false)
    }

    func testCombinedChoiceUpdatesBothDevicesAndInvalidatesTheirRequests() throws {
        let name = "CaptureChoicesTests.\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        let choices = CaptureChoices(settings: settings)
        defer { settings.removePersistentDomain(forName: name) }
        let site = "https://example.test:8443"
        for value: Bool? in [true, false, nil] {
            let affected = choices.set(value, for: .cameraAndMicrophone, origin: site)
            for kind: CaptureChoices.Kind in [.camera, .microphone, .cameraAndMicrophone] {
                let key = "capture.\(site)|\(kind.suffix)"
                XCTAssertEqual(settings.object(forKey: key) as? Bool, value)
                XCTAssertTrue(affected.contains(key))
            }
        }
    }

    func testOldCombinedGrantDoesNotAllowMicrophoneWhenItIsUnset() throws {
        let name = "CaptureChoicesTests.\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        let choices = CaptureChoices(settings: settings)
        defer { settings.removePersistentDomain(forName: name) }
        let site = "https://example.test:8443"
        choices.set(true, for: .cameraAndMicrophone, origin: site)
        choices.set(nil, for: .microphone, origin: site)
        XCTAssertEqual(choices.choice(.camera, origin: site), .allow)
        XCTAssertEqual(choices.choice(.microphone, origin: site), .ask)
        XCTAssertFalse(choices.combinedAllowed(origin: site))
    }

    func testDefaultPortVariantsAreShownAndEditedWithoutChangingOtherKinds() throws {
        let name = "CaptureChoicesTests.\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        let choices = CaptureChoices(settings: settings)
        defer { settings.removePersistentDomain(forName: name) }
        let site = "https://example.test"
        let suffix = "\(WKMediaCaptureType.camera.rawValue)"
        let plain = "capture.\(site)|\(suffix)"
        let port = "capture.\(site):443|\(suffix)"
        settings.set(true, forKey: plain)
        XCTAssertEqual(choices.choice(.camera, origin: site), .allow)
        XCTAssertEqual(choices.mediaDecision(.camera, origin: "\(site):443"), true)
        settings.set(false, forKey: "capture.\(site)|\(WKMediaCaptureType.microphone.rawValue)")
        XCTAssertTrue(choices.combinedBlocked(origin: "\(site):443"))
        settings.set(false, forKey: port)
        settings.set(true, forKey: "capture.\(site)|location")
        XCTAssertEqual(choices.choice(.camera, origin: site), .different)
        XCTAssertEqual(choices.mediaDecision(.camera, origin: site), false)
        choices.set(false, for: .camera, origin: site)
        XCTAssertEqual(settings.object(forKey: plain) as? Bool, false)
        XCTAssertEqual(settings.object(forKey: port) as? Bool, false)
        XCTAssertEqual(choices.choice(.location, origin: site), .allow)
        choices.set(nil, for: .camera, origin: site)
        XCTAssertNil(settings.object(forKey: plain))
        XCTAssertNil(settings.object(forKey: port))
    }
}
