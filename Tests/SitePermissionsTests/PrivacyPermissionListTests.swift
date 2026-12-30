import Foundation
import XCTest
@testable import SitePermissions

@MainActor
final class PrivacyPermissionListTests: XCTestCase {
    func testListAndResetKeepOriginAndPermissionBoundaries() throws {
        let suite = "PrivacyPermissionListTests.\(UUID())"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        let choices = CaptureChoices(settings: settings)
        defer { settings.removePersistentDomain(forName: suite) }

        let origin = "https://example.test"
        let explicit = origin + ":443"
        choices.set(true, for: .camera, origin: origin)
        choices.set(false, for: .location, origin: origin)
        choices.set(true, for: .location, origin: explicit)
        choices.set(false, for: .notifications, origin: origin + ":8443")
        let combined = CaptureChoices.keys(.cameraAndMicrophone, origin: origin)[0]
        settings.set(true, forKey: combined)

        let entries = choices.saved()
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(entries.filter { $0.kind == .camera }.map(\.origin), [origin])
        let record = try XCTUnwrap(entries.first { $0.kind == .location && $0.origin == explicit })
        XCTAssertTrue(record.alternativeSpelling)
        XCTAssertEqual(record.choice, .allow)

        choices.set(nil, for: record.kind, origin: record.origin)
        XCTAssertEqual(choices.choice(.location, origin: explicit), .ask)
        XCTAssertEqual(choices.choice(.location, origin: origin), .refuse)
        XCTAssertEqual(choices.choice(.camera, origin: origin), .allow)
        XCTAssertEqual(choices.choice(.notifications, origin: origin + ":8443"), .refuse)
        XCTAssertTrue(settings.bool(forKey: combined))
    }
}
