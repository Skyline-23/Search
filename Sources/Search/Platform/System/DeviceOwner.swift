import AppKit
import Combine
import LocalAuthentication

/// Only passwords may use the Mac's "passcode not set" exception. A
/// protected card requires an authenticated context for its keychain read.
enum OwnerProof {
    case approved(LAContext)
    case noPasscode
    case refused

    static func unavailable(_ error: NSError?) -> Self {
        error?.domain == LAErrorDomain && error?.code == LAError.Code.passcodeNotSet.rawValue
            ? .noPasscode : .refused
    }

    var allowsPassword: Bool {
        switch self {
        case .approved, .noPasscode: return true
        case .refused: return false
        }
    }
}

@MainActor
protocol DeviceOwner {
    var canAuthenticate: Bool { get }
    func evaluate(_ reason: String) -> AnyPublisher<OwnerProof, Never>
}

extension DeviceOwner {
    /// The first answer is final. A lock or a disappearing provider while
    /// the user is deciding must dismiss the pending question as refused.
    func request(_ reason: String, until invalidated: AnyPublisher<Void, Never>) -> AnyPublisher<OwnerProof, Never> {
        evaluate(reason)
            .prefix(untilOutputFrom: invalidated)
            .append(.refused)
            .first()
            .eraseToAnyPublisher()
    }
}

struct SystemOwner: DeviceOwner {
    var canAuthenticate: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    func evaluate(_ reason: String) -> AnyPublisher<OwnerProof, Never> {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return Just(OwnerProof.unavailable(error)).eraseToAnyPublisher()
        }
        // A one-shot subscriber cancels as soon as it receives a value.
        // The card reader still needs the context after that handoff.
        var pending: LAContext? = context
        return Future<OwnerProof, Never> { resolve in
            Task { @MainActor in
                let approved = await withCheckedContinuation { answer in
                    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
                        answer.resume(returning: ok)
                    }
                }
                resolve(.success(approved ? .approved(context) : .refused))
            }
        }
        .handleEvents(receiveOutput: { _ in pending = nil }, receiveCancel: { pending?.invalidate() })
        .eraseToAnyPublisher()
    }
}

/// A probe never presents a system authentication dialog. The production
/// adapter does not consult these values, even when a test runs nearby.
@MainActor
final class ProbeOwner: DeviceOwner {
    var canAuthenticate: Bool { unavailable == nil }
    var answer: Bool?
    var unavailable: LAError.Code?

    func evaluate(_ reason: String) -> AnyPublisher<OwnerProof, Never> {
        if let unavailable {
            let error = NSError(domain: LAErrorDomain, code: unavailable.rawValue)
            return Just(OwnerProof.unavailable(error)).eraseToAnyPublisher()
        }
        return Just(answer == true ? OwnerProof.approved(LAContext()) : .refused).eraseToAnyPublisher()
    }
}

@MainActor
enum ScreenLock {
    /// Subscribe lazily with the first request. The owning application
    /// determines which notification centers may end an approval.
    static func events(workspace: NotificationCenter, distributed: NotificationCenter) -> AnyPublisher<Void, Never> {
        let events = [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification].map { workspace.publisher(for: $0) }
        return Publishers.MergeMany(events + [distributed.publisher(for: .init("com.apple.screenIsLocked"))])
            .flatMap { _ -> AnyPublisher<Void, Never> in
                if Thread.isMainThread { return Just(()).eraseToAnyPublisher() }
                return Just(()).receive(on: DispatchQueue.main).eraseToAnyPublisher()
            }
            .eraseToAnyPublisher()
    }
}
