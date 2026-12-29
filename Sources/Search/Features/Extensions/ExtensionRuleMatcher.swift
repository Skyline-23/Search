import Foundation

/// One bounded work item. A late result must never modify a request that
/// has already proceeded without its headers.
protocol ExtensionRuleJob: Sendable {
    associatedtype Output: Sendable
    func evaluate() -> Output
}

/// The extension message contains WebKit's immutable JSON values only.
/// Keep its value snapshot off the main actor, without carrying a view,
/// port or request into the matching queue.
@available(macOS 15.4, *)
struct ExtensionHeaderJob: ExtensionRuleJob, @unchecked Sendable {
    let matcher: ExtensionRuleMatcher
    let rules: [[String: Any]]
    let url: URL
    let method: String
    let deadline: Date

    func evaluate() -> [ExtensionFetch.HeaderChange]? {
        matcher.headerChanges(rules, url: url, method: method, deadline: deadline)
    }
}

/// One profile's budgets and compiled rules. The slow-pattern set and
/// lane table have separate locks. NSCache synchronizes its own access.
/// Evaluation and waiting always happen outside those locks.
@available(macOS 15.4, *)
final class ExtensionRuleMatcher: @unchecked Sendable {
    /// What the rules that match this request do to its headers, as Chrome
    /// orders them: the highest priority first; an allow rule at the same
    /// or a higher priority than a header rule cancels it; for each header
    /// the first rule decides — a set or a remove ends it, an append lets
    /// only later appends add to it. Nothing for a request to an app on this
    /// Mac may touch its Origin or Sec-* headers: local apps go by Origin.
    /// Matching stops at `deadline` (nothing is changed then); nil if so.
    func headerChanges(_ rules: [[String: Any]], url: URL, method: String,
                                          deadline: Date = .distantFuture) -> [ExtensionFetch.HeaderChange]? {
        var matching: [(priority: Int, id: Int, type: String, rule: [String: Any])] = []
        for rule in rules {
            guard Date() < deadline else { return nil }
            guard let type = (rule["action"] as? [String: Any])?["type"] as? String, type == "modifyHeaders" || type == "allow",
                  let verdict = ruleMatches(rule["condition"] as? [String: Any] ?? [:], url: url, method: method, deadline: deadline)
            else { continue }
            guard verdict else { continue }
            matching.append(((rule["priority"] as? Int) ?? 1, (rule["id"] as? Int) ?? 0, type, rule))
        }
        guard Date() < deadline else { return nil }
        let allowedAbove = matching.filter { $0.type == "allow" }.map(\.priority).max()
        let ordered = matching.filter { item in item.type == "modifyHeaders" && (allowedAbove.map { item.priority > $0 } ?? true) }
            .sorted { $0.priority != $1.priority ? $0.priority > $1.priority : $0.id < $1.id }
        let local = ExtensionFetch.loopback(url)
        var first = [String: String](), changes: [ExtensionFetch.HeaderChange] = []
        for item in ordered {
            for entry in ((item.rule["action"] as? [String: Any])?["requestHeaders"] as? [[String: Any]]) ?? [] {
                guard let name = entry["header"] as? String, ExtensionFetch.ruleMayChange(name),
                      let operation = entry["operation"] as? String, ["set", "remove", "append"].contains(operation) else { continue }
                let key = name.lowercased()
                if local && (key == "origin" || key.hasPrefix("sec-")) { continue }
                let value = entry["value"] as? String
                if operation != "remove" {
                    guard let value, !ExtensionFetch.breaksLine(value) else { continue }
                }
                if let decided = first[key], decided != "append" || operation != "append" { continue }
                if first[key] == nil { first[key] = operation }
                changes.append(ExtensionFetch.HeaderChange(name: name, operation: operation, value: value))
            }
        }
        return changes
    }

    /// Whether a rule's condition takes this request, as Chrome reads it
    /// for a request the extension itself makes: resource type
    /// xmlhttprequest, from no tab and no site. A condition this can't
    /// judge (domainType, initiator domains), or a regexFilter Chrome
    /// wouldn't take, doesn't match. Nil if the deadline passed.
    private func ruleMatches(_ c: [String: Any], url: URL, method: String, deadline: Date = .distantFuture) -> Bool? {
        guard let host = url.host?.lowercased() else { return false }
        let strings = { (key: String) in (c[key] as? [Any])?.compactMap { ($0 as? String)?.lowercased() } }
        let ints = { (key: String) in (c[key] as? [Any])?.compactMap { $0 as? Int } }
        let under = { (domains: [String]) in domains.contains { host == $0 || host.hasSuffix("." + $0) } }
        if c["domainType"] != nil || c["initiatorDomains"] != nil || c["domains"] != nil { return false }
        if let types = strings("resourceTypes"), !types.contains("xmlhttprequest") { return false }
        if let types = strings("excludedResourceTypes"), types.contains("xmlhttprequest") { return false }
        if let methods = strings("requestMethods"), !methods.contains(method.lowercased()) { return false }
        if let methods = strings("excludedRequestMethods"), methods.contains(method.lowercased()) { return false }
        if let domains = strings("requestDomains"), !under(domains) { return false }
        if let domains = strings("excludedRequestDomains"), under(domains) { return false }
        if let tabs = ints("tabIds"), !tabs.contains(-1) { return false }
        if let tabs = ints("excludedTabIds"), tabs.contains(-1) { return false }
        let sensitive = c["isUrlFilterCaseSensitive"] as? Bool ?? false
        let address = url.absoluteString
        if let filter = c["urlFilter"] as? String {
            // Over 8 KB of address a filter isn't tried, nor one that once
            // took too long; and it stops at the deadline.
            guard filter.utf8.count <= 4096, address.utf8.count <= 8192, !tooSlow("url:" + filter) else { return false }
            let started = Date()
            let found = ExtensionFetch.urlFilterMatches(filter, address, caseSensitive: sensitive, deadline: deadline)
            if Date().timeIntervalSince(started) > 0.02 { markTooSlow("url:" + filter) }
            guard let found else { return nil }
            guard found else { return false }
        }
        if let source = c["regexFilter"] as? String {
            // Over 2 KB of address, a regex isn't tried: the work grows with
            // it. Nor one that has once taken too long.
            guard address.utf16.count <= 2048, !tooSlow(source), let regex = compiled(source, caseSensitive: sensitive) else { return false }
            let started = Date()
            let found = ExtensionFetch.regexMatches(regex, address, deadline: deadline)
            if Date().timeIntervalSince(started) > 0.02 { markTooSlow(source) }
            return found
        }
        return true
    }

    /// Patterns (regexes, and urlFilters as "url:…") that once took over
    /// 20 ms on an address: never tried again
    /// this run (their rules don't match). ICU reports progress (and so can
    /// be stopped) between attempts at each place in the address, not inside
    /// one attempt: one that backtracks runs on (measured: `^(a|aa)*c$` over
    /// 60 characters ran 0.6 s past a 50 ms deadline). So a request waits
    /// for matching no longer than its budget
    /// (see `within`), and a slow pattern isn't given a second go.
    private var slow = Set<String>()
    private let slowLock = NSLock()
    func tooSlow(_ source: String) -> Bool { slowLock.withLock { slow.contains(source) } }
    func markTooSlow(_ source: String) { _ = slowLock.withLock { slow.insert(source) } }

    /// Compiled once, kept for the next request.
    private let regexCache: NSCache<NSString, NSRegularExpression> = {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 1000
        return cache
    }()

    private func compiled(_ source: String, caseSensitive: Bool) -> NSRegularExpression? {
        guard ExtensionFetch.regexAllowed(source) else { return nil }
        let key = ((caseSensitive ? "1" : "0") + source) as NSString
        if let regex = regexCache.object(forKey: key) { return regex }
        guard let regex = try? NSRegularExpression(pattern: source, options: caseSensitive ? [] : [.caseInsensitive]) else { return nil }
        regexCache.setObject(regex, forKey: key)
        return regex
    }

    /// Whichever comes first, once.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    /// `work` off the main actor; nil if it hasn't finished within `seconds`
    /// (it is then left to finish on its own, unwaited for).
    /// Each extension's matching, on a queue of its own: work given up on
    /// keeps one thread at most, never one per request. Past a few waiting,
    /// a new one isn't queued at all (nil, as if late).
    private final class Lane: @unchecked Sendable {
        let queue: DispatchQueue
        private let lock = NSLock()
        private var waiting = 0
        init(_ id: String) { queue = DispatchQueue(label: "search.extension-fetch.rules." + id, qos: .userInitiated) }
        func enter() -> Bool { lock.lock(); defer { lock.unlock() }; guard waiting < 4 else { return false }; waiting += 1; return true }
        func leave() { lock.lock(); waiting -= 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return waiting }
    }
    private var lanes: [String: Lane] = [:]
    private let lanesLock = NSLock()
    private func lane(_ id: String) -> Lane {
        lanesLock.lock(); defer { lanesLock.unlock() }
        if let lane = lanes[id] { return lane }
        let lane = Lane(id)
        lanes[id] = lane
        return lane
    }
    /// Test runs: how many of an extension's matchings are queued or running.
    func waiting(for id: String) -> Int { lane(id).count }

    func within<Job: ExtensionRuleJob>(_ seconds: TimeInterval, lane id: String,
                                       _ job: Job) async -> Job.Output? {
        let lane = lane(id)
        guard lane.enter() else { return nil }
        return await withCheckedContinuation { (finished: CheckedContinuation<Job.Output?, Never>) in
            let once = Once()
            lane.queue.async {
                let value = job.evaluate()
                lane.leave()
                if once.first() { finished.resume(returning: value) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if once.first() { finished.resume(returning: nil) }
            }
        }
    }
}
