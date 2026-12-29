import Combine
import Foundation

/// The WebKit stores that share one set of profile rules also share one
/// restore queue. Only their sign-in service can receive their cookie reads.
@MainActor
struct WebsiteSessions {
    let cookies: SessionCookies
    let sharing: SharedSignIns
    let resets: SiteDataReload

    init(settings: UserDefaults, directory: ProfileDirectory, folder: URL,
         policy: any PageLoadPrerequisite, observeInput: Bool) {
        let reads = PassthroughSubject<SessionCookies.Snapshot, Never>()
        cookies = SessionCookies(settings: settings, folder: folder, policy: policy,
                                 observeInput: observeInput, snapshots: reads)
        resets = SiteDataReload(sessions: cookies)
        sharing = SharedSignIns(settings: settings, directory: directory, sessions: cookies,
                                reads: reads.eraseToAnyPublisher())
    }
}
