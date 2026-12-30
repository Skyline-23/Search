import Foundation
import os

/// Settings, imports and redirects use the same rule. One download owns
/// its byte counter and an ephemeral session with the caller's proxy.
package enum FilterSubscription {
    package static let sizeLimit = 50_000_000

    package enum Failure: LocalizedError {
        case refused, tooLarge

        package var errorDescription: String? {
            switch self {
            case .refused: return "The server refused the HTTPS download"
            case .tooLarge: return "Filter lists can be up to 50 MB"
            }
        }
    }

    package static func url(_ text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: value), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = "https"
        parts.host = host
        parts.fragment = nil
        if parts.port == 443 { parts.port = nil }
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url
    }

    package static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 60
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        return config
    }

    package static func fetch(_ url: URL, using config: URLSessionConfiguration) async throws -> Data {
        guard Self.url(url.absoluteString) != nil else { throw Failure.refused }
        let watcher = Limit()
        let session = URLSession(configuration: config, delegate: watcher, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let result: (URL, URLResponse)
        do {
            result = try await session.download(from: url, delegate: watcher)
        } catch {
            if watcher.exceededLimit { throw Failure.tooLarge }
            throw error
        }
        let (file, response) = result
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.url?.scheme?.lowercased() == "https" else { throw Failure.refused }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= sizeLimit else { throw Failure.tooLarge }
        return try Data(contentsOf: file)
    }

    final class Limit: NSObject, URLSessionDownloadDelegate, Sendable {
        private let tooLarge = OSAllocatedUnfairLock(initialState: false)

        var exceededLimit: Bool { tooLarge.withLock { $0 } }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let url = request.url, FilterSubscription.url(url.absoluteString) != nil else { return nil }
            return request
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > Int64(FilterSubscription.sizeLimit) || totalBytesExpectedToWrite > Int64(FilterSubscription.sizeLimit) {
                tooLarge.withLock { $0 = true }
                downloadTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}
