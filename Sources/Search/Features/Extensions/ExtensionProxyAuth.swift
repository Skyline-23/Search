import Combine
import ExtensionRelay
import Foundation
import WebKit

/// The port an extension's worker opens while it has a blocking
/// webRequest.onAuthRequired listener, and the questions asked on it.
@available(macOS 15.4, *)
@MainActor
final class ExtensionProxyAuth {
    static let name = ExtensionShims.application + ".proxyauth"

    private final class Ear {
        /// Scoped by profile, as ExtensionWatch keeps its ears.
        let extensionID: String
        let port: WKWebExtension.MessagePort
        weak var context: WKWebExtensionContext?
        weak var owner: Extensions?
        var listening = false
        var worker = false
        let opened = Date()
        init(extensionID: String, port: WKWebExtension.MessagePort, context: WKWebExtensionContext, owner: Extensions) {
            self.extensionID = extensionID
            self.port = port
            self.context = context
            self.owner = owner
        }
    }

    private var ears: [ObjectIdentifier: Ear] = [:]
    /// Questions waiting, each with the port it was asked on: an answer is
    /// taken only from there, so one extension can't answer, or cancel, a
    /// question put to another. Their names are random for the same reason.
    private var pending: [String: Question] = [:]

    private struct Question {
        let ear: ObjectIdentifier
        let done: CheckedContinuation<ProxyCredentials?, Never>
        let expiry: AnyCancellable
    }

    private func forget(_ key: ObjectIdentifier) {
        ears[key] = nil
        for (id, question) in pending where question.ear == key {
            pending.removeValue(forKey: id)?.done.resume(returning: nil)
        }
    }

    /// Chrome's rule for a blocking onAuthRequired: "webRequest" itself, and
    /// "webRequestAuthProvider" (MV3) or "webRequestBlocking" (MV2). The
    /// port is opened by hand as well as by the shim, so it is checked here.
    nonisolated static func mayAnswer(_ permissions: Set<String>) -> Bool {
        permissions.contains("webRequest")
            && (permissions.contains("webRequestAuthProvider") || permissions.contains("webRequestBlocking"))
    }

    /// A blocking onAuthRequired is for an extension that asked for it, as
    /// in Chrome's MV3: webRequestAuthProvider, or MV2's webRequestBlocking.
    func connect(_ port: WKWebExtension.MessagePort, from context: WKWebExtensionContext, owner: Extensions) throws {
        let id = context.uniqueIdentifier
        guard Self.mayAnswer(ExtensionShims.allowed(id, context: context)) else {
            throw ExtensionShims.Unsupported(what: "The extension never asked for \u{201C}webRequest\u{201D} and \u{201C}webRequestAuthProvider\u{201D}")
        }
        for (key, ear) in ears where ear.port.isDisconnected { forget(key) }
        let ear = Ear(extensionID: owner.scoped(id), port: port, context: context, owner: owner)
        let key = ObjectIdentifier(ear)
        ears[key] = ear
        port.messageHandler = { [weak self, weak ear] message, _ in
            MainActor.assumeIsolated {
                guard let self, let ear, self.ears[key] === ear, let message = message as? [String: Any] else { return }
                if message["listen"] as? Bool == true {
                    ear.listening = true
                    ear.worker = message["worker"] as? Bool == true
                    if !ear.port.isDisconnected { ear.port.sendMessage(["listening": true], completionHandler: nil) }
                    return
                }
                guard let answer = message["answer"] as? String, self.pending[answer]?.ear == key,
                      let waiting = self.pending.removeValue(forKey: answer)?.done else { return }
                if message["cancel"] as? Bool == true { waiting.resume(returning: nil); return }
                let given = message["authCredentials"] as? [String: Any]
                if let user = given?["username"] as? String, let password = given?["password"] as? String {
                    waiting.resume(returning: ProxyCredentials(username: user, password: password))
                } else {
                    waiting.resume(returning: nil)
                }
            }
        }
        port.disconnectHandler = { [weak self, weak ear] _ in
            MainActor.assumeIsolated {
                guard let self, let ear, self.ears[key] === ear else { return }
                self.forget(key)
            }
        }
        port.sendMessage(["ready": true], completionHandler: nil)
    }

    func workerGone(of extensionID: String) {
        for (key, ear) in ears where ear.extensionID == extensionID && ear.worker {
            forget(key)
            if !ear.port.isDisconnected { ear.port.disconnect() }
        }
    }

    private func listening(_ extensionID: String) -> [Ear] {
        ears.values.filter { $0.extensionID == extensionID && $0.listening && !$0.port.isDisconnected }
    }

    /// Asks the extension in control first, then any other of the same
    /// profile that listens, as Chrome asks every extension with a listener;
    /// the first sign-in given is the one used. The one in control, if it
    /// isn't listening, is woken or nudged and given a few seconds to.
    /// Another profile's extensions never hear of it.
    func ask(_ challenge: ProxyChallenge, controller: String, in owner: Extensions) async -> ProxyCredentials? {
        let first = owner.scoped(controller)
        var order = [first]
        for ear in ears.values where ear.owner === owner && ear.listening && !order.contains(ear.extensionID)
            && mayHear(ear, of: challenge, in: owner) {
            order.append(ear.extensionID)
        }
        for id in order {
            if listening(id).isEmpty, id == first {
                for step in 0..<40 where listening(id).isEmpty {
                    guard !Task.isCancelled else { return nil }
                    if step % 10 == 0 { nudge(id, controller: controller, in: owner) }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            // The one in control too: Chrome asks a blocking listener only
            // about a request its host permissions reach, a proxy's
            // challenge included, and so does this.
            for ear in listening(id) where mayHear(ear, of: challenge, in: owner) {
                if let given = await ask(ear, challenge) { return given }
            }
        }
        return nil
    }

    /// The one in control isn't listening: its worker is woken, or a port
    /// open and silent a while is let go, as one WebKit opens when it
    /// starts a worker again (Tailchrome's, every 30 s) can carry nothing
    /// either way. The shim opens another when its port goes.
    private func nudge(_ id: String, controller: String, in owner: Extensions) {
        let open = ears.filter { $0.value.extensionID == id && !$0.value.port.isDisconnected }
        if open.isEmpty { owner.contexts[controller]?.loadBackgroundContent { _ in } }
        // One just opened is given the time its hello takes.
        for (key, ear) in open where Date().timeIntervalSince(ear.opened) > 2 {
            forget(key)
            ear.port.disconnect()
        }
    }

    /// An extension hears of a request only as Chrome would tell it: with
    /// access to its address, and let into private tabs if it is from one.
    /// The one in control as well: without access to the address, its
    /// listener isn't asked and the page gets the proxy's 407.
    private func mayHear(_ ear: Ear, of challenge: ProxyChallenge, in owner: Extensions) -> Bool {
        guard let context = ear.context, let url = URL(string: challenge.url) else { return false }
        return Self.hears(access: context.hasAccess(to: url), inPrivate: challenge.inPrivate, letIntoPrivate: owner.mayGoPrivate(context))
    }

    nonisolated static func hears(access: Bool, inPrivate: Bool, letIntoPrivate: Bool) -> Bool {
        access && (!inPrivate || letIntoPrivate)
    }

    private func ask(_ ear: Ear, _ challenge: ProxyChallenge) async -> ProxyCredentials? {
        let question = UUID().uuidString
        let details: [String: Any] = [
            "requestId": question, "url": challenge.url, "method": challenge.method,
            "frameId": -1, "parentFrameId": -1, "tabId": -1, "type": "other",
            "timeStamp": Date().timeIntervalSince1970 * 1000,
            "statusCode": 407, "statusLine": "HTTP/1.1 407 Proxy Authentication Required",
            "isProxy": true, "scheme": challenge.scheme, "realm": challenge.realm,
            "challenger": ["host": challenge.proxyHost, "port": Int(challenge.proxyPort)],
        ]
        return await withCheckedContinuation { done in
            let expiry = Just(question).delay(for: .seconds(10), scheduler: DispatchQueue.main).sink { [weak self] id in
                self?.pending.removeValue(forKey: id)?.done.resume(returning: nil)
            }
            pending[question] = Question(ear: ObjectIdentifier(ear), done: done, expiry: expiry)
            ear.port.sendMessage(["ask": question, "details": details]) { [weak self] error in
                guard error != nil else { return }
                MainActor.assumeIsolated { self?.pending.removeValue(forKey: question)?.done.resume(returning: nil) }
            }
        }
    }
}
