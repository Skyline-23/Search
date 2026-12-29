import XCTest
@testable import Search

final class PasswordImportTests: XCTestCase {
    private struct Source: PasswordReading {
        func read(profile: String?) throws -> Chromium.Found {
            XCTAssertFalse(Thread.isMainThread)
            guard profile == "test" else { throw Chromium.Trouble.noPassphrase }
            return Chromium.Found(logins: [
                Login(host: "one.test", user: "A", password: "fixture"),
                Login(host: "two.test", user: "B", password: "fixture")
            ], never: ["never.test", "never.test"], skipped: 3, undecrypted: 4)
        }
    }

    private struct Destination: PasswordSaving {
        let acceptsWrites: Bool

        func save(_ login: Login) -> Bool {
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertTrue(acceptsWrites, "A refused read cannot be applied")
            return login.host == "one.test"
        }
    }

    @MainActor
    func testOnlyCountsSuccessfulWritesAndKeepsLoginsOffTheMainThread() async throws {
        let worker = PasswordImport()
        let result = await worker.run(from: Source(), profile: "test", to: Destination(acceptsWrites: true))
        XCTAssertEqual(try result.get(), .init(read: 2, kept: 1, skipped: 3, undecrypted: 4, never: ["never.test"]))
    }

    @MainActor
    func testRefusedSourceDoesNotWriteAnything() async {
        let worker = PasswordImport()
        let result = await worker.run(from: Source(), profile: nil, to: Destination(acceptsWrites: false))
        guard case .failure(Chromium.Trouble.noPassphrase) = result else {
            return XCTFail("The sheet needs the original refusal to explain how to retry")
        }
    }
}
