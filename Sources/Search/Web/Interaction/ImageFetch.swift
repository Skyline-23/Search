import Foundation
import os

/// Taken in the pieces the network hands over: reading them a byte at a time
/// (URLSession's `bytes`) took twenty seconds for a 3 MB picture, which is
/// what Copy Image waited on.
final class ImageFetch: NSObject, URLSessionDataDelegate {
    private struct State: Sendable {
        var received = Data()
        var reply: CheckedContinuation<Data?, Never>?
        var finished = false
    }

    private let limit: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    private init(limit: Int) { self.limit = limit }

    @concurrent static func read(_ url: URL, limit: Int, over session: URLSession) async -> Data? {
        let reader = ImageFetch(limit: limit)
        let task = session.dataTask(with: url)
        task.delegate = reader

        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                let ready = reader.state.withLock { state in
                    guard !state.finished else { return false }
                    state.reply = reply
                    return true
                }
                if ready { task.resume() } else { reply.resume(returning: nil) }
            }
        } onCancel: {
            reader.finish(success: false)
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        let fine = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? true
        return fine && response.expectedContentLength <= Int64(limit) ? .allow : .cancel
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let accepted = state.withLock { state in
            guard !state.finished, data.count <= limit - state.received.count else { return false }
            state.received.append(data)
            return true
        }
        if !accepted {
            finish(success: false)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(success: error == nil)
    }

    /// Cancellation can arrive before registration or race the last packet.
    /// Hand the result to just one caller and release the bytes immediately.
    private func finish(success: Bool) {
        let (reply, data) = state.withLock { state in
            defer { state = State(finished: true) }
            return (state.reply, success && !state.received.isEmpty ? state.received : nil)
        }
        reply?.resume(returning: data)
    }
}
