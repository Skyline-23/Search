import Foundation
import WebFeeds

protocol FeedLoading: Sendable {
    func load(_ url: URL) async -> Result<Feed.Read, Feed.Problem>
}

/// A reader belongs to one pin library. Do not create a session on launch
/// when the user has no live folders. Keep website sign-ins out of feed requests.
actor FeedSession: FeedLoading {
    private var connection: URLSession?

    deinit { connection?.invalidateAndCancel() }

    private func session() -> URLSession {
        if let connection { return connection }
        let connection = URLSession(configuration: Self.configuration())
        self.connection = connection
        return connection
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpAdditionalHeaders = [
            "Accept": "application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.5, */*;q=0.1",
        ]
        return config
    }

    /// The feed at `url`, or, for a page, the feed the page points to.
    func load(_ url: URL) async -> Result<Feed.Read, Feed.Problem> {
        let session = session()
        switch await Self.fetch(url, using: session) {
        case .failure(let problem): return .failure(problem)
        case .success(let data):
            if let read = Feed.parse(data, url: url) { return .success(read) }
            guard let found = Feed.discover(data, page: url), found != url else { return .failure(.notAFeed) }
            switch await Self.fetch(found, using: session) {
            case .failure(let problem): return .failure(problem)
            case .success(let data): return Feed.parse(data, url: found).map { .success($0) } ?? .failure(.notAFeed)
            }
        }
    }

    private static func fetch(_ url: URL, using session: URLSession) async -> Result<Data, Feed.Problem> {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return .failure(.notAFeed) }
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(from: url)
            defer { bytes.task.cancel() }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return .failure(.network) }
            if response.expectedContentLength > Feed.maxBytes { return .failure(.tooBig) }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > Feed.maxBytes { return .failure(.tooBig) }
            }
            return .success(data)
        } catch {
            return .failure(.network)
        }
    }
}
