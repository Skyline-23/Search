import Combine
import WebKit

/// Once confirmed, clearing runs to completion even if the window closes.
/// WebKit owns the stores, the network adapter owns the application cache.
/// All callers observe the same work, including late bench subscribers.
@MainActor
struct WebsiteDataRemoval {
    enum Contents { case sites, cache }

    let cookies: SessionCookies
    let responses: ProxySessions.Responses

    func clear(_ contents: Contents, in stores: [WKWebsiteDataStore]) -> AnyPublisher<Void, Never> {
        let types: Set<String>
        switch contents {
        case .sites:
            types = WKWebsiteDataStore.allWebsiteDataTypes()
        case .cache:
            // Remove a service worker's stale copies (#793), keeping the
            // worker itself, its subscriptions, sign-ins and offline data.
            types = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                     WKWebsiteDataTypeOfflineWebApplicationCache, WKWebsiteDataTypeFetchCache]
        }
        var jobs = stores.map { store in
            Future<Void, Never> { done in
                if contents == .sites { cookies.forget(store) }
                store.removeData(ofTypes: types, modifiedSince: .distantPast) {
                    // Discard reads which started before WebKit cleared it.
                    if contents == .sites { cookies.forgotten(store) }
                    done(.success(()))
                }
            }
        }
        if contents == .cache {
            // Downloads and update checks use Foundation's cache (#1438).
            // Removing disk responses can take longer than one UI frame.
            jobs.append(Future { done in
                Task {
                    await responses.clear()
                    done(.success(()))
                }
            })
        }
        return Publishers.MergeMany(jobs).collect().map { _ in () }.eraseToAnyPublisher()
    }
}
