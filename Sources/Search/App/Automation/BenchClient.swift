import Combine
import Foundation

/// One line in, one answer out. A script which reads slowly must not keep
/// the main queue busy while the socket has no room for the next bytes.
@MainActor
final class BenchClient {
    let reply = AutomationReply()
    private let fd: Int32
    private let screens: BenchScreens
    private let input = PassthroughSubject<[String: Any], Never>()
    var requests: AnyPublisher<[String: Any], Never> { input.eraseToAnyPublisher() }

    private let reader: DispatchSourceRead
    private var writer: DispatchSourceWrite?
    private let sources = DispatchGroup()
    private var bytes = Data()
    private var sent = 0
    private var answered = false
    private var closed = false

    /// Takes ownership of the descriptor, including on failure.
    init?(fd: Int32, screens: BenchScreens) {
        self.screens = screens
        let flags = fcntl(fd, F_GETFL)
        guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            close(fd)
            return nil
        }
        self.fd = fd
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        sources.enter()
        reader.setCancelHandler { [sources] in sources.leave() }
        reader.setEventHandler { [weak self] in self?.read() }
        reply.keep(reply.messages.sink { [weak self] in self?.say($0) })
        reader.resume()
    }

    private func read() {
        guard !closed, !answered else { return }
        var chunk = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(fd, &chunk, chunk.count)
        guard count > 0 else {
            if count == 0 || (errno != EAGAIN && errno != EINTR) { drop() }
            return
        }
        let start = bytes.endIndex
        bytes.append(contentsOf: chunk[0..<count])
        guard bytes.count <= 4_000_000 else {
            reply.send(["error": "request too long"])
            return
        }
        guard let newline = bytes[start...].firstIndex(of: 0x0A) else { return }
        let line = bytes[..<newline]
        bytes = Data()
        reader.cancel()
        guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            reply.send(["error": "not a JSON object"])
            return
        }
        input.send(request)
    }

    private func say(_ answer: [String: Any]) {
        guard !closed, !answered else { return }
        answered = true
        reader.cancel()
        var answer = answer
        if !screens.caught.isEmpty { answer["onScreen"] = screens.caught }
        bytes = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data("{\"error\":\"unwritable answer\"}".utf8)
        bytes.append(0x0A)
        flush()
    }

    private func flush() {
        guard !closed else { return }
        // One nonblocking write is enough for most answers. For a long
        // answer yield between chunks, including when the peer is ready.
        let count = min(65536, bytes.count - sent)
        let written = bytes.withUnsafeBytes { buffer in
            Darwin.write(fd, buffer.baseAddress!.advanced(by: sent), count)
        }
        if written > 0 {
            sent += written
            if sent == bytes.count { return drop() }
        } else if written == 0 || (errno != EAGAIN && errno != EINTR) {
            return drop()
        }
        guard writer == nil else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
        sources.enter()
        source.setCancelHandler { [sources] in sources.leave() }
        source.setEventHandler { [weak self] in self?.flush() }
        writer = source
        source.resume()
    }

    func drop() {
        guard !closed else { return }
        closed = true
        reply.cancel()
        reader.cancel()
        writer?.cancel()
        writer = nil
        bytes = Data()
        // Dispatch may still be detaching either source. Do not let the
        // descriptor number be reused until both cancellation handlers ran.
        sources.notify(queue: .main) { [fd] in close(fd) }
        input.send(completion: .finished)
    }
}
