import XCTest
@testable import Search

@MainActor
final class PairingWorkerTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// Suspend at the new await point, independently of machine speed.
    private actor Gate: PairingPreparing {
        let entered = AsyncStream<Void>.makeStream()
        private var waiting: CheckedContinuation<Void, Never>?

        func client(base64: Bool) async -> SRPClient {
            await withCheckedContinuation {
                waiting = $0
                entered.continuation.yield()
            }
            return SRPClient(base64: base64)
        }

        func release() {
            waiting?.resume()
            waiting = nil
        }
    }

    private final class Link: AppleLink {
        let events = AppleLinkEvents()
        var started = 0
        var stopped = 0
        var sent = 0
        func start() throws { started += 1 }
        func stop() { stopped += 1 }
        func send(_ message: [String: Any]) throws {
            switch message["cmd"] as? Int {
            case AppleCommand.hello.rawValue:
                events.message(AppleMessages.hello())
            case AppleCommand.handshake.rawValue:
                sent += 1
                throw ApplePasswordsError.gone
            default:
                break
            }
        }
    }

    func testDisconnectDuringPreparationLeavesTheNextConnectionAlone() async {
        let gate = Gate()
        var entered = gate.entered.stream.makeAsyncIterator()
        let first = Link(), next = Link()
        let apple = ApplePasswords(helper: TestAppleHelper { first.started == 0 ? first : next }, preparation: gate)
        let old = Task { await apple.connect() }
        _ = await entered.next()
        XCTAssertEqual(apple.state, .starting)
        apple.disconnect()
        let fresh = Task { await apple.connect() }
        await gate.release()
        await old.value
        _ = await entered.next()
        XCTAssertEqual(first.sent, 0)
        XCTAssertEqual(first.stopped, 1)
        XCTAssertEqual(next.started, 1)
        // The old process can still drain a final message and exit
        // after a new request has claimed the helper slot.
        first.events.message(["cmd": AppleCommand.reloginNeeded.rawValue])
        first.events.end()
        XCTAssertEqual(next.stopped, 0)
        XCTAssertEqual(apple.state, .starting)
        await gate.release()
        await fresh.value
        XCTAssertEqual(next.sent, 1)
    }

    func testCancellingTaskDuringPreparationSendsNoHandshake() async {
        let gate = Gate()
        var entered = gate.entered.stream.makeAsyncIterator()
        let link = Link()
        let apple = ApplePasswords(helper: TestAppleHelper { link }, preparation: gate)
        let attempt = Task { await apple.connect() }
        _ = await entered.next()
        attempt.cancel()
        await gate.release()
        await attempt.value
        XCTAssertEqual(link.sent, 0)
        XCTAssertEqual(link.stopped, 1)
        XCTAssertEqual(apple.state, .idle)
    }
}
