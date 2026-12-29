import Combine
import WebKit

/// The first navigation needs both shared sign-ins and the shield.
/// Subsequent loads already have a view and take the gates in sequence.
@MainActor
struct PageLoading {
    var signIns: any PageLoadPrerequisite
    let shield: Shield
    let dev: DevMode

    func ready(in store: WKWebsiteDataStore) -> AnyPublisher<Void, Never> {
        signIns.beforeLoad(in: store)
            .zip(shield.readyForLoad).map { _ in () }.eraseToAnyPublisher()
    }
}
