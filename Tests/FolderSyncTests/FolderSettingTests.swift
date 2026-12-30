import FolderSync
import XCTest

final class FolderSettingTests: XCTestCase {
    func testTheFileKeysAndApplicationOrderStayCompatible() {
        let keys = FolderSetting.allCases.map(\.rawValue)
        XCTAssertEqual(keys, [
            "look", "glyph", "search.engine", "search.custom", "search.customSuggest", "search.suggest",
            "search.keywords", "spaces", "pins.list", "pins.home", "tabs.close.after", "tabs.newPlace",
            "tabs.shortcuts", "shield", "privacy.clickIDs", "privacy.gpc", "bookmarks.bar", "bookmarks.side",
            "quit.confirm",
        ])
        XCTAssertEqual(FolderSetting.allCases.map(\.item), keys.map { "set:" + $0 })
    }

    func testOnlyRetiredAndDefaultedFieldsUseCompatibilityRules() {
        let settings = FolderSetting.allCases
        XCTAssertEqual(settings.filter(\.keepsAgreementUntilChosen), [.glyph])
        XCTAssertEqual(settings.filter { !$0.acceptsChange(includingRetired: false) }, [.pinsGoHome])
        XCTAssertTrue(settings.allSatisfy { $0.acceptsChange(includingRetired: true) })
    }
}
