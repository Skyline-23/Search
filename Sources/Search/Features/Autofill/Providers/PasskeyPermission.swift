import AuthenticationServices
import Combine
import EventDelivery

typealias PasskeyAccess = ASAuthorizationWebBrowserPublicKeyCredentialManager.AuthorizationState

@MainActor
protocol PasskeyPermissionSource {
    var access: PasskeyAccess { get }
    func request() -> AnyPublisher<Void, Never>
}

struct MacPasskeyPermission: PasskeyPermissionSource {
    var access: PasskeyAccess {
        ASAuthorizationWebBrowserPublicKeyCredentialManager().authorizationStateForPlatformCredentials
    }

    func request() -> AnyPublisher<Void, Never> {
        Future { resolve in
            Task { @MainActor in
                let manager = ASAuthorizationWebBrowserPublicKeyCredentialManager()
                _ = await manager.requestAuthorizationForPublicKeyCredentials()
                resolve(.success(()))
            }
        }.eraseToAnyPublisher()
    }
}

/// Settings and explicit ceremonies in one application share a single
/// system question. Merely displaying a suggestion only reads `access`.
@MainActor
final class PasskeyPermission {
    private let source: (any PasskeyPermissionSource)?
    private let requests = OneShotSubscriptions()
    private var waiting: Future<Void, Never>?
    private var completion: AnyCancellable?

    init(source: (any PasskeyPermissionSource)?) {
        self.source = source
    }

    var access: PasskeyAccess { source?.access ?? .notDetermined }

    func pending() -> AnyPublisher<Void, Never>? {
        guard let source, source.access == .notDetermined else { return nil }
        if let waiting { return waiting.eraseToAnyPublisher() }
        let response = requests.start(source.request(), cancelled: ())
        waiting = response
        completion = response.sink { [weak self] in self?.waiting = nil }
        return response.eraseToAnyPublisher()
    }

    func ask() -> AnyPublisher<Void, Never> {
        pending() ?? Just(()).eraseToAnyPublisher()
    }
}

struct PasskeyActivity {
    private(set) var asked = 0
    private(set) var last: [String: Any] = [:]

    mutating func record(_ request: [String: Any]) {
        asked += 1
        last = request
    }
}
