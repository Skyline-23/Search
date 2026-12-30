import SwiftUI
import Translation
import TranslationRules

/// Own one session for the lifetime of this page and language pair. A
/// download needs a presenting view. Installed languages on macOS 26 can
/// instead keep their session entirely inside a worker.
@MainActor
final class TranslationLease {
    let queue = TranslationQueue()
    private var host: NSView?
    private var worker: Task<Void, Never>?

    private init() {}

    @available(macOS 26, *)
    static func installed(from: Locale.Language, to target: Locale.Language, fast: Bool) -> TranslationLease {
        let lease = TranslationLease()
        let consumer = TranslationConsumer(queue: lease.queue)
        lease.worker = Task.detached(priority: .userInitiated) {
            #if compiler(>=6.3)
            if #available(macOS 26.4, *) {
                let session = TranslationSession(installedSource: from, target: target,
                                                 preferredStrategy: fast ? .lowLatency : .highFidelity)
                await consumer.run(session)
                return
            }
            #endif
            await consumer.run(TranslationSession(installedSource: from, target: target))
        }
        return lease
    }

    @available(macOS 15, *)
    static func presented(from: Locale.Language, to target: Locale.Language, fast: Bool, in content: NSView) -> TranslationLease {
        let lease = TranslationLease()
        let configuration: TranslationSession.Configuration
        #if compiler(>=6.3)
        if #available(macOS 26.4, *) {
            configuration = .init(source: from, target: target, preferredStrategy: fast ? .lowLatency : .highFidelity)
        } else {
            configuration = .init(source: from, target: target)
        }
        #else
        configuration = .init(source: from, target: target)
        #endif
        let view = NSHostingView(rootView: SessionHost(configuration: configuration,
                                                       consumer: TranslationConsumer(queue: lease.queue)))
        view.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        view.alphaValue = 0.01
        content.addSubview(view)
        lease.host = view
        return lease
    }

    func close() {
        guard worker != nil || host != nil else { return }
        worker?.cancel()
        worker = nil
        host?.removeFromSuperview()
        host = nil
        Task { [queue] in await queue.close() }
    }

    isolated deinit { close() }
}

@available(macOS 15, *)
private struct SessionHost: View {
    let configuration: TranslationSession.Configuration
    let consumer: TranslationConsumer

    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .translationTask(configuration, action: consumer.run)
    }
}

/// Never export the session provided to translationTask. Consume all batches
/// inside that action, then wake pending callers when the view disappears.
@available(macOS 15, *)
private struct TranslationConsumer: Sendable {
    let queue: TranslationQueue

    func run(_ session: TranslationSession) async {
        guard let batches = await queue.takeBatches() else { return }
        for await batch in batches {
            guard !Task.isCancelled else { break }
            guard await queue.isPending(batch) else { continue }
            let requests = batch.strings.enumerated().map {
                TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
            }
            do {
                var out = batch.strings
                for response in try await session.translations(from: requests) {
                    if let index = response.clientIdentifier.flatMap(Int.init), out.indices.contains(index) {
                        out[index] = response.targetText
                    }
                }
                await queue.complete(batch, with: .success(out))
            } catch {
                await queue.complete(batch, with: .failure(error))
            }
        }
        await queue.close()
    }
}
