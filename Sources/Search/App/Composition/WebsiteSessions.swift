import Combine
import Foundation
import WebKit

/// The WebKit stores that share one set of profile rules also share one
/// restore queue. Only their sign-in service can receive their cookie reads.
@MainActor
struct WebsiteSessions {
    let cookies: SessionCookies
    let sharing: SharedSignIns
    let resets: SiteDataReload
    let removal: WebsiteDataRemoval
    private let clearing: AnyCancellable
    private let restorations: AnyCancellable?

    init(settings: UserDefaults, directory: ProfileDirectory, folder: URL,
         responses: ProxySessions.Responses, policy: any PageLoadPrerequisite, observeInput: Bool,
         restorations: AnyPublisher<WKWebsiteDataStore, Never>? = nil) {
        let reads = PassthroughSubject<SessionCookies.Snapshot, Never>()
        cookies = SessionCookies(settings: settings, folder: folder, policy: policy,
                                 observeInput: observeInput, snapshots: reads)
        self.restorations = restorations?.sink { [weak cookies] store in cookies?.keep(store) }
        resets = SiteDataReload(sessions: cookies)
        removal = WebsiteDataRemoval(cookies: cookies, responses: responses)
        sharing = SharedSignIns(settings: settings, directory: directory, sessions: cookies,
                                reads: reads.eraseToAnyPublisher())
        // A removed store may only have an identifier. Clear its saved
        // cookies and sharing state even if no page opened it this run.
        clearing = directory.websites.willClear.sink { [weak cookies, weak sharing] change in
            cookies?.forget(identifier: change.id)
            sharing?.forget(identifier: change.id)
        }
    }
}
