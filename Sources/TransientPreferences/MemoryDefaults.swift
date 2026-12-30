import Foundation

/// Instance-local preferences for code that needs the Foundation interface
/// but must not read or mutate a persistent suite. Use a real store to test
/// relaunch, managed defaults, KVO or communication between processes.
package final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    private var registered: [String: Any] = [:]
    private let lock = NSLock()

    package init() { super.init(suiteName: nil)! }

    package override func object(forKey key: String) -> Any? { lock.withLock { values[key] ?? registered[key] } }
    package override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    package override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
    package override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }
    package override func set(_ value: Int, forKey key: String) { set(value as Any, forKey: key) }
    package override func set(_ value: Swift.Float, forKey key: String) { set(value as Any, forKey: key) }
    package override func set(_ value: Double, forKey key: String) { set(value as Any, forKey: key) }
    package override func set(_ url: URL?, forKey key: String) { set(url?.absoluteString as Any?, forKey: key) }
    package override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    package override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    package override func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }
    package override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    package override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    package override func integer(forKey key: String) -> Int { (object(forKey: key) as? NSNumber)?.intValue ?? 0 }
    package override func float(forKey key: String) -> Swift.Float { (object(forKey: key) as? NSNumber)?.floatValue ?? 0 }
    package override func double(forKey key: String) -> Double { (object(forKey: key) as? NSNumber)?.doubleValue ?? 0 }
    package override func bool(forKey key: String) -> Bool { (object(forKey: key) as? NSNumber)?.boolValue ?? false }
    package override func url(forKey key: String) -> URL? { (object(forKey: key) as? String).flatMap(URL.init(string:)) }
    package override func dictionaryRepresentation() -> [String: Any] {
        lock.withLock { registered.merging(values) { _, value in value } }
    }

    package override func register(defaults defaultsToRegister: [String: Any]) {
        lock.withLock { registered.merge(defaultsToRegister) { _, value in value } }
    }

    // This instance has no backing domain. A package cannot inspect or
    // remove a named persistent domain through its fallback handle.
    package override func persistentDomain(forName domainName: String) -> [String: Any]? { nil }
    package override func synchronize() -> Bool { true }
    package override func removePersistentDomain(forName domainName: String) {}
    package override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {}
}
