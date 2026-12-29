import Foundation
import SyncModels
import XCTest

final class SyncModelsTests: XCTestCase {
    func testPhoneTabsWithNoGroupsHaveTheSameWireFormatAfterReading() throws {
        let old = Data(#"{"at":0,"name":"Phone","platform":"ios","tabs":[{"title":"한글","url":"https://example.org/"}]}"#.utf8)
        let tabs = try XCTUnwrap(SyncRecord.decode(DeviceTabs.self, old))
        XCTAssertNil(tabs.groups)
        XCTAssertNil(tabs.tabs.first?.group)
        XCTAssertEqual(tabs.sections.first?.pages, tabs.tabs)
        XCTAssertEqual(SyncRecord.outgoing(tabs, over: nil, shape: .device, fields: nil), old)
    }

    func testGroupingKeepsTheOrderOfGroupsPagesAndUnassignedTabs() {
        let a = UUID(), b = UUID()
        let groups = [DeviceTabs.Group(id: a, name: "A"), .init(id: b, name: "B", colour: 3, collapsed: true)]
        let tabs = DeviceTabs(name: "Mac", platform: "macos", at: Date(), tabs: [
            .init(url: "https://b.example/", title: "1", group: b), .init(url: "https://free.example/", title: "2"),
            .init(url: "https://a.example/", title: "3", group: a), .init(url: "https://old.example/", title: "4", group: UUID()),
            .init(url: "https://b.example/two", title: "5", group: b)
        ], groups: groups)
        XCTAssertEqual(tabs.sections.map { $0.group?.name }, ["A", "B", nil])
        XCTAssertEqual(tabs.sections.map { $0.pages.map(\.title) }, [["3"], ["1", "5"], ["2", "4"]])
    }

    func testPrivatePinnedLocalAndRepeatedTabsAreExcluded() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/"))
        let pages = DeviceTabs.pages([
            (url, "personal", true, false), (url, "pin", false, true), (url, "first", false, false),
            (url, "second", false, false), (URL(fileURLWithPath: "/tmp/test"), "local", false, false)
        ])
        XCTAssertEqual(pages, [.init(url: url.absoluteString, title: "first")])
    }

    func testDeletingAnOwnedSettingKeepsUnknownKeysFromAnotherClient() throws {
        let old = Data(#"{"engine":"abc","look":"dark","future":{"option":1}}"#.utf8)
        let out = try XCTUnwrap(SyncRecord.outgoing(SharedSettings(look: "light"), over: old,
                                                   shape: .settings, fields: ["engine", "look"]))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), #"{"future":{"option":1},"look":"light"}"#)
    }

    func testPinIDsKeepUnrecognizedDesktopFieldsOnAPhoneWrite() throws {
        let old = Data(#"[{"id":"a","letter":"X","folder":"f","pair":"p"},{"id":"b","letter":"B"}]"#.utf8)
        let phone = [["id":"a", "letter":"A"]]
        let out = try XCTUnwrap(SyncRecord.outgoing(phone, over: old, shape: .pins, fields: ["id", "letter"]))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), #"[{"folder":"f","id":"a","letter":"A","pair":"p"}]"#)
    }
}
