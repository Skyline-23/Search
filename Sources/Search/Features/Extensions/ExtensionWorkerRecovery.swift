import Combine
import EventDelivery
import WebKit

/// Passive port subscriptions, scoped to the native background they belong to.
/// Neither this bridge nor its messages can initiate recovery or call APIs.
/// `hold`, for a worker with a port to an app, only keeps one that runs.
@available(macOS 15.4, *)
@MainActor
final class ExtensionWorkerRecovery {
    private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    private var handlers: [String: Handler] = [:]
    private var contexts: [String: WeakContext] = [:]
    private var backgrounds: [String: Background] = [:]
    private var generations: [String: Int] = [:]
    private struct Observation {
        var lifetime: UUID?
        let request: UUID?
        let reply: PageReply<Int?>
    }
    private var waiting: [String: [String: Observation]] = [:]
    static let observerLimit = 4096

    private final class WeakContext {
        weak var value: WKWebExtensionContext?
        init(_ value: WKWebExtensionContext) { self.value = value }
    }
    private final class Background {
        weak var view: WKWebView?
        let lifetime = UUID()
        init(_ view: WKWebView) { self.view = view }
    }

    /// Written into newly installed shims. Worker-only wake does not advance
    /// it: a new page must not mistake earlier idle wakes for its own restart.
    func generation(for id: String) -> Int { generations[id, default: 0] }

    func attach(_ controller: WKUserContentController) {
        guard !controllers.contains(controller) else { return }
        controllers.add(controller)
        for handler in handlers.values { handler.attach(controller) }
    }

    /// Registration precedes controller.load because its first background
    /// callback can be synchronous. Restore the previous registration
    /// on failure unless a newer registration has already replaced it.
    func register(_ context: WKWebExtensionContext, load: () throws -> Void) rethrows {
        let id = context.uniqueIdentifier
        let previous = contexts[id], previousBackground = backgrounds[id]
        let addedHandler = handlers[id] == nil
        contexts[id] = WeakContext(context)
        if addedHandler {
            let handler = Handler(id: id, owner: self)
            handlers[id] = handler
            for controller in controllers.allObjects { handler.attach(controller) }
        }
        do { try load() }
        catch {
            if contexts[id]?.value === context {
                if addedHandler { unregister(id) }
                contexts[id] = previous
                backgrounds[id] = previousBackground
            }
            throw error
        }
    }

    /// A replacement/removal must not carry this extension's bridge into
    /// future tabs. Automatic same-context recovery deliberately keeps it.
    func unregister(_ id: String) {
        if let handler = handlers.removeValue(forKey: id) {
            for controller in controllers.allObjects { handler.detach(controller) }
        }
        contexts[id] = nil
        backgrounds[id] = nil
        let replies = waiting.removeValue(forKey: id) ?? [:]
        replies.values.forEach { $0.reply.answer(nil) }
    }

    private func lifetime(for id: String) -> UUID? {
        guard let context = contexts[id]?.value, context.isLoaded else { return nil }
        // Public loadBackgroundContent returns only an error, not whether
        // it replaced anything. WebKit's read-only view identity distinguishes
        // a running background from a connect that is about to wake a new one.
        let selector = NSSelectorFromString("_backgroundWebView")
        guard context.responds(to: selector),
              let view = context.perform(selector)?.takeUnretainedValue() as? WKWebView else { return nil }
        created(view, in: context)
        return backgrounds[id]?.lifetime
    }

    /// The worker running now, if one is.
    func worker(of id: String) -> UUID? { lifetime(for: id) }

    /// Gives a running worker its 30 idle seconds again. WebKit counts them
    /// from the last time it was asked for its background, and asking for
    /// one that runs does nothing else. Only for the worker named: one that
    /// has gone, or been replaced, isn't started again by this.
    func hold(_ id: String, worker: UUID) {
        guard lifetime(for: id) == worker else { return }
        contexts[id]?.value?.loadBackgroundContent { _ in }
    }

    func observe(_ id: String, generation: Int, token: String) async -> Int? {
        let request = UUID()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { done in
                observe(id, generation: generation, token: token, lifetime: lifetime(for: id), request: request) {
                    $0.sink { done.resume(returning: $0) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id, token: token, request: request) }
        }
    }

    func observe(_ id: String, generation: Int, token: String, lifetime: UUID?, request: UUID? = nil,
                 connect: (AnyPublisher<Int?, Never>) -> AnyCancellable) {
        let reply = PageReply<Int?>(dismissed: nil, connect: connect)
        let current = self.generation(for: id)
        guard !token.isEmpty, token.count <= 128, generation >= 0, generation <= current else { reply.answer(nil); return }
        guard generation == current else { reply.answer(current); return }
        guard waiting[id]?[token] != nil || (waiting[id]?.count ?? 0) < Self.observerLimit else {
            reply.answer(nil)
            return
        }
        // Publish after replacement. A subscriber may immediately register
        // another port, cancel this one or retire the worker.
        let observation = Observation(lifetime: lifetime, request: request, reply: reply)
        let old = waiting[id, default: [:]].updateValue(observation, forKey: token)
        old?.reply.answer(nil)
    }

    func cancel(_ id: String, token: String, request: UUID? = nil) {
        // A cancelled task can run its handler after a new page has reused
        // its token. Explicit WebKit disconnects target the current port.
        if let request, waiting[id]?[token]?.request != request { return }
        let old = waiting[id]?.removeValue(forKey: token)
        if waiting[id]?.isEmpty == true { waiting[id] = nil }
        old?.reply.answer(nil)
    }

    func restarted(_ id: String, replacingContext: Bool = true) {
        let generation = generation(for: id) + (replacingContext ? 1 : 0)
        generations[id] = generation
        backgrounds[id] = nil
        let replies = waiting.removeValue(forKey: id) ?? [:]
        replies.values.forEach { $0.reply.answer(generation) }
    }

    func created(_ view: WKWebView, in context: WKWebExtensionContext) {
        let id = context.uniqueIdentifier
        guard contexts[id]?.value === context, context.isLoaded,
              backgrounds[id]?.view !== view else { return }
        let background = Background(view)
        backgrounds[id] = background
        watchRetirement(of: view, id: id, lifetime: background.lifetime)
        // The worker before this one is gone, and its hosts with it.
        let owner = Extensions.owner(of: context)
        let scope = owner?.scoped(id) ?? id
        owner?.ports.stopWorkerHosts(of: scope)
        owner?.watch.workerGone(of: scope)
        owner?.proxyAuth.workerGone(of: scope)
        createdWorker(id, lifetime: background.lifetime)
    }

    private struct Retirement: Sendable {
        let id: String
        let lifetime: UUID
    }

    private lazy var retirements = PassthroughSubject<Retirement, Never>()
    private var retiring: AnyCancellable?

    /// WebKit may release a background view on another thread. Keep only
    /// the worker identity and its event stream on the view. The receiver
    /// and all port state remain with this profile.
    private final class Sentinel {
        private let event: Retirement
        private let stream: PassthroughSubject<Retirement, Never>

        init(_ event: Retirement, stream: PassthroughSubject<Retirement, Never>) {
            self.event = event
            self.stream = stream
        }

        deinit { stream.send(event) }
    }

    func watchRetirement(of view: AnyObject, id: String, lifetime: UUID) {
        if retiring == nil {
            retiring = retirements.receive(on: DispatchQueue.main).sink { [weak self] event in
                self?.retired(event.id, lifetime: event.lifetime)
            }
        }
        let token = Sentinel(Retirement(id: id, lifetime: lifetime), stream: retirements)
        objc_setAssociatedObject(view, associatedObjectKey(Sentinel.self), token, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// The worker that `lifetime` names is gone. As in Chrome, its ports
    /// hear onDisconnect now, not when something later wakes a new worker.
    func retired(_ id: String, lifetime: UUID) {
        if backgrounds[id]?.lifetime == lifetime { backgrounds[id] = nil }
        var replies: [PageReply<Int?>] = []
        for (token, observation) in waiting[id] ?? [:] where observation.lifetime == lifetime {
            waiting[id]?.removeValue(forKey: token)
            replies.append(observation.reply)
        }
        if waiting[id]?.isEmpty == true { waiting[id] = nil }
        let generation = generation(for: id)
        replies.forEach { $0.answer(generation) }
    }

    func createdWorker(_ id: String, lifetime: UUID) {
        var replies: [PageReply<Int?>] = []
        for (token, var observation) in waiting[id] ?? [:] {
            if observation.lifetime == nil {
                // The caller connected while no background existed. It is
                // waiting for this one; it did not belong to the retired one.
                observation.lifetime = lifetime
                waiting[id]?[token] = observation
            } else if observation.lifetime != lifetime {
                waiting[id]?.removeValue(forKey: token)
                replies.append(observation.reply)
            }
        }
        // Remove old observers before callbacks can register fresh ports.
        let generation = generation(for: id)
        replies.forEach { $0.answer(generation) }
    }

    @MainActor
    private final class Handler: NSObject, WKScriptMessageHandlerWithReply {
        let id: String
        weak var owner: ExtensionWorkerRecovery?
        let world: WKContentWorld
        /// Beside it in the same world, with the same life: a content
        /// script's own script that a page's policy refused (see
        /// ExtensionPageScript).
        let pageScript: ExtensionPageScript.Handler

        init(id: String, owner: ExtensionWorkerRecovery) {
            self.id = id
            self.owner = owner
            pageScript = ExtensionPageScript.Handler(id: id)
            // WebKit uses this shared named world for isolated scripts.
            // Retained through recovery; no website main-world handler is added.
            world = .world(name: "WebExtension-" + id)
            super.init()
        }

        func attach(_ controller: WKUserContentController) {
            controller.addScriptMessageHandler(self, contentWorld: world, name: "searchWorkerRecovery")
            pageScript.attach(controller)
        }

        func detach(_ controller: WKUserContentController) {
            controller.removeScriptMessageHandler(forName: "searchWorkerRecovery", contentWorld: world)
            pageScript.detach(controller)
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
            guard let request = message.body as? [String: Any], let token = request["token"] as? String,
                  !token.isEmpty, token.count <= 128 else { replyHandler(nil, "Invalid observer"); return }
            guard let owner, owner.handlers[id] === self else {
                replyHandler(nil, "Extension registration was replaced")
                return
            }
            if request["cancel"] as? Bool == true {
                owner.cancel(id, token: token)
                replyHandler(nil, nil)
                return
            }
            guard owner.contexts[id]?.value?.isLoaded == true else {
                replyHandler(nil, "Extension context is not loaded")
                return
            }
            guard let generation = request["generation"] as? Int, generation >= 0,
                  generation <= owner.generation(for: id) else { replyHandler(nil, "Invalid worker generation"); return }
            owner.observe(id, generation: generation, token: token, lifetime: owner.lifetime(for: id)) {
                $0.sink { replyHandler($0, nil) }
            }
        }
    }
}
