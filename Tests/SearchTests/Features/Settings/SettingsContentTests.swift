import SwiftUI
import XCTest
@testable import Search

@MainActor
final class SettingsContentTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private final class Labels {
        let title = "Done"
    }

    func testConstructedSettingsDoNotKeepTheSourceOfTheirLabelsAlive() {
        weak var released: Labels?

        func makePanel() -> some View {
            let labels = Labels()
            released = labels
            return Plate("Preferences", close: {}) {
                GroupBlock(title: "Appearance", icon: "paintbrush") {
                    Card {
                        Line("Theme") { Text(labels.title) }
                        SettingRow(icon: "sun.min", title: "Light", detail: "Day") {
                            Text(labels.title)
                        }
                    }
                }
            } foot: {
                Text(labels.title)
            }
        }

        let panel = makePanel()
        withExtendedLifetime(panel) {
            XCTAssertNil(released)
        }
    }
}
