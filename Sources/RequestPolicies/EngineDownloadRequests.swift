import Combine
import Foundation

/// The engine can arrive through its publisher's CDN. HTTPS is required
/// on every hop. The installer verifies the pinned size and digest.
package final class EngineDownloadRequests: NSObject, URLSessionDownloadDelegate, Sendable {
    @MainActor private let changes = PassthroughSubject<Double, Never>()
    @MainActor package var progress: AnyPublisher<Double, Never> { changes.eraseToAnyPublisher() }
    package let size: Int64

    package init(size: Int64) {
        self.size = size
    }

    package func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        let done = Double(totalBytesWritten) / Double(max(1, size))
        Task { @MainActor [weak self] in self?.changes.send(min(1, done)) }
        if totalBytesWritten > size + 1024 { downloadTask.cancel() }
    }

    package func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {}

    package func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        request.url?.scheme?.lowercased() == "https" ? request : nil
    }
}
