import Foundation
import Combine

/// Data owned by a single load of one extension. Profiles may load the
/// same identifier at the same version from different package directories.
@available(macOS 15.4, *)
@MainActor
final class ExtensionRun {
    struct Panel {
        var path: String?
        var enabled = true
        var opensOnClick = false
        var tabs: [Int: (path: String?, enabled: Bool?)] = [:]
        var tabIDs: [Int: Tab.ID] = [:]

        func options(for number: Int?) -> (path: String?, enabled: Bool, ownPath: Bool) {
            let own = number.flatMap { tabs[$0] }
            return (own?.path ?? path, own?.enabled ?? enabled, own?.path != nil)
        }
    }

    /// Hosts are owned by the inspected pane. A registration belongs to
    /// this load of this extension and never keeps an inspector alive.
    private(set) lazy var inspectors = NSMapTable<NSString, ExtensionDevtoolsHost>.strongToWeakObjects()
    private(set) lazy var scripts = ExtensionScriptFiles()
    private var executed = Set<String>()

    func hasExecuted(_ token: String) -> Bool { executed.contains(token) }

    /// Two concurrent reads can finish together. Claim on the main actor
    /// immediately before calling WebKit and remember the rollover token.
    func claim(_ token: String) -> Bool {
        guard !hasExecuted(token) else { return false }
        if executed.count >= 1000 { executed.removeAll(keepingCapacity: true) }
        executed.insert(token)
        return true
    }

    func retry(_ token: String) { executed.remove(token) }

    var panel = Panel()
    var popups: [String: String] = [:]
    var headers: (version: String, sets: [String: [[String: Any]]])?
    var keepAwake: AnyCancellable?
}

@available(macOS 15.4, *)
@MainActor
final class ExtensionRuns {
    private var running: [String: ExtensionRun] = [:]

    subscript(id: String) -> ExtensionRun {
        if let run = running[id] { return run }
        let run = ExtensionRun()
        running[id] = run
        return run
    }

    func unload(_ id: String) {
        // An asynchronous file read may still be holding the old run.
        // End the power assertion now, regardless of that read's lifetime.
        running.removeValue(forKey: id)?.keepAwake = nil
    }

    func retire() {
        for run in running.values { run.keepAwake = nil }
        running.removeAll()
    }
}
