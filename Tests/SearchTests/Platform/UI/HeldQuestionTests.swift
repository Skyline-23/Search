import AppKit
import Combine
import XCTest
@testable import Search

@MainActor
final class HeldQuestionTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testOnlyQuestionsBelongingToThePageFollowATab() {
        _ = NSApplication.shared
        let windows = isolatedWindows()
        let first = windows.makeWindow(record: WindowRecord())
        let second = windows.makeWindow(record: WindowRecord())
        defer { first.closeAll(); second.closeAll() }
        let tab = UUID()
        var statuses = [HeldQuestion.Action]()
        var permissions = [HeldQuestion.Action]()
        let prompt = HeldQuestion(travels: true) { $0.sink { statuses.append($0) } }
        let permission = HeldQuestion(travels: false) { $0.sink { permissions.append($0) } }
        first.prompts.heldDialogs[tab] = [permission, prompt]
        let following = first.handOverQuestions(for: tab)
        XCTAssertEqual(permissions, [.dismiss])
        XCTAssertTrue(statuses.isEmpty)
        XCTAssertNil(first.prompts.heldDialogs[tab])
        second.activeID = tab
        second.takeQuestions(following, for: tab)
        prompt.dismiss()
        permission.present()
        XCTAssertEqual(statuses, [.present])
        XCTAssertEqual(permissions, [.dismiss])
    }

    func testAbandoningAQuestionDeliversOneDismissal() {
        var statuses = [HeldQuestion.Action]()
        autoreleasepool {
            let question = HeldQuestion(travels: true) { $0.sink { statuses.append($0) } }
            XCTAssertTrue(question.travels)
        }
        XCTAssertEqual(statuses, [.dismiss])
    }

    func testPaneRepliesAreTerminalAndKeepTextLocalToTheirQuestion() {
        var replies = [PaneQuestion.Answer]()
        autoreleasepool {
            let first = PaneQuestion(tab: UUID(), host: "a.test", message: "Name", kind: .prompt("")) {
                $0.sink { replies.append($0) }
            }
            first.answer(ok: true, text: "One")
            first.answer(ok: false)
            _ = PaneQuestion(tab: UUID(), host: "b.test", message: "Name", kind: .prompt("")) {
                $0.sink { replies.append($0) }
            }
        }
        XCTAssertEqual(replies.map { $0.ok }, [true, false])
        XCTAssertEqual(replies.map { $0.text }, ["One", nil])
    }
}
