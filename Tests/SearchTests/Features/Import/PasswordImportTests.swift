import XCTest
@testable import Search

final class PasswordImportTests: XCTestCase {
    @MainActor
    func testOnlyCountsSuccessfulWritesAndKeepsLoginsOffTheMainThread() async throws {
        let worker = PasswordImport()
        let result = await worker.run(read: {
            XCTAssertFalse(Thread.isMainThread)
            return Chromium.Found(logins: [
                Login(host: "one.test", user: "A", password: "fixture"),
                Login(host: "two.test", user: "B", password: "fixture")
            ], never: ["never.test", "never.test"], skipped: 3, undecrypted: 4)
        }, save: { login in
            XCTAssertFalse(Thread.isMainThread)
            return login.host == "one.test"
        })
        XCTAssertEqual(try result.get(), .init(read: 2, kept: 1, skipped: 3, undecrypted: 4, never: ["never.test"]))
    }

    @MainActor
    func testRefusedSourceDoesNotWriteAnything() async {
        let worker = PasswordImport()
        let result = await worker.run(read: { throw Chromium.Trouble.noPassphrase }, save: { _ in
            XCTFail("A refused read cannot be applied")
            return false
        })
        guard case .failure(Chromium.Trouble.noPassphrase) = result else {
            return XCTFail("The sheet needs the original refusal to explain how to retry")
        }
    }
}
