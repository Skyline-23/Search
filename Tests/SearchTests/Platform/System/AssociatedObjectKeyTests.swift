import Foundation
import XCTest
@testable import Search

final class AssociatedObjectKeyTests: XCTestCase {
    private final class Slot<Value> {}

    func testDifferentRecipientsAndSpecializationsDoNotShareValues() {
        let first = NSObject(), second = NSObject()
        let text = associatedObjectKey(Slot<String>.self)
        let count = associatedObjectKey(Slot<Int>.self)
        XCTAssertNotEqual(text, count)
        XCTAssertEqual(text, associatedObjectKey(Slot<String>.self))
        objc_setAssociatedObject(first, text, "one", .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        objc_setAssociatedObject(first, count, 1, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        objc_setAssociatedObject(second, count, 2, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        XCTAssertEqual(objc_getAssociatedObject(first, text) as? String, "one")
        XCTAssertNil(objc_getAssociatedObject(second, text))
        XCTAssertEqual(objc_getAssociatedObject(first, count) as? Int, 1)
        XCTAssertEqual(objc_getAssociatedObject(second, count) as? Int, 2)
    }
}
