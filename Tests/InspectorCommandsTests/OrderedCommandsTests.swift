import InspectorCommands
import XCTest

final class OrderedCommandsTests: XCTestCase {
    @MainActor
    private final class Target {
        var log: [Int] = []
        lazy var commands = OrderedCommands<Step>(self)
    }

    @MainActor
    private final class Gate {
        let entered = AsyncStream<Void>.makeStream()
        private var continuation: CheckedContinuation<Void, Never>?

        func wait() async {
            await withCheckedContinuation {
                continuation = $0
                entered.continuation.yield()
            }
        }

        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    private enum Step: InspectionCommand {
        case record(Int)
        case reenter
        case hold(Gate)

        func deliver(to target: Target) async {
            switch self {
            case .record(let number):
                target.log.append(number)
            case .reenter:
                target.log.append(1)
                target.commands.send(.record(3))
                await Task.yield()
            case .hold(let gate):
                await gate.wait()
                target.log.append(Task.isCancelled ? -1 : 0)
            }
        }
    }

    @MainActor
    func testReentrantCommandJoinsTheEndAndSettledIncludesIt() async {
        let target = Target()
        target.commands.send(.reenter)
        target.commands.send(.record(2))
        await target.commands.settled()
        XCTAssertEqual(target.log, [1, 2, 3])
    }

    @MainActor
    func testCancellationDropsBothKindsOfWaitingWorkWithoutOvertakingTheActiveCommand() async {
        let left = Target()
        let right = Target()
        let gate = Gate()
        var started = gate.entered.stream.makeAsyncIterator()
        left.commands.send(.hold(gate))
        left.commands.send(.record(1))
        _ = await started.next()
        left.commands.send(.record(2))
        left.commands.cancel()
        left.commands.send(.record(3))
        right.commands.send(.record(4))
        await right.commands.settled()
        XCTAssertEqual(right.log, [4])
        XCTAssertTrue(left.log.isEmpty)
        gate.release()
        await left.commands.settled()
        XCTAssertEqual(left.log, [-1, 3])
    }

    @MainActor
    func testWaitingForDeliveryDoesNotKeepTheInspectorAlive() async {
        weak var weakOwner: Target?
        let commands: OrderedCommands<Step>
        do {
            let owner = Target()
            weakOwner = owner
            commands = owner.commands
            commands.send(.record(1))
        }
        XCTAssertNil(weakOwner)
        await commands.settled()
    }
}
