import Combine
import QuartzCore

// What pages out of sight say about themselves, told to the window together.
//
// A mail or a chat left open keeps changing its title, its icon and its
// address, and each change told the window by itself. Its row is little to
// draw, but SwiftUI goes through the whole window for any change at all:
// with 40 tabs, three pages counting in their titles ten times a second cost
// Search twenty times the work the pages did (#2878).
//
// So the tabs behind share one clock: the first change is on screen by the
// next frame, along with whatever came with it, and the ones after wait for
// the next beat, half a second on. Only the drawing waits. The values are
// always the page's own, and what listens to them ($title, $address) hears
// each one as it comes. The page in front, and any not in the row (a peek, a
// small window), are told at once, as before.

@MainActor
final class TabPace {
    static let every: TimeInterval = 0.5
    /// A page's title, address and icon come one after the other.
    static let together: TimeInterval = 1.0 / 60

    @MainActor
    protocol Clock {
        var now: TimeInterval { get }
        func beat(after delay: TimeInterval) -> AnyPublisher<Void, Never>
    }

    private struct DisplayClock: Clock {
        var now: TimeInterval { CACurrentMediaTime() }
        func beat(after delay: TimeInterval) -> AnyPublisher<Void, Never> {
            Just(()).delay(for: .seconds(delay), scheduler: DispatchQueue.main).eraseToAnyPublisher()
        }
    }

    private let clock: any Clock
    private var beat: AnyCancellable?

    init(clock: (any Clock)? = nil) {
        self.clock = clock ?? DisplayClock()
    }

    private let waiting = NSHashTable<Tab>.weakObjects()
    private var last: TimeInterval = -.infinity

    func changing(_ tab: Tab) {
        guard let browser = tab.delegate as? Browser, browser.keepsBehind(tab) else {
            tab.objectWillChange.send()
            return
        }
        waiting.add(tab)
        guard beat == nil else { return }
        let wait = max(Self.together, last + Self.every - clock.now)
        beat = clock.beat(after: wait).first().sink { [weak self] in self?.tell() }
    }

    private func tell() {
        beat = nil
        last = clock.now
        let tabs = waiting.allObjects
        waiting.removeAllObjects()
        tabs.forEach { $0.objectWillChange.send() }
    }
}

/// `@Published` for what a page changes by itself: the same to read, set and
/// listen to, the window told through TabPace.
@MainActor
@propertyWrapper
struct Paced<Value> {
    private var value: Value
    private let heard: CurrentValueSubject<Value, Never>

    init(wrappedValue: Value) {
        value = wrappedValue
        heard = CurrentValueSubject(wrappedValue)
    }

    @available(*, unavailable, message: "a tab's own")
    var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }

    var projectedValue: AnyPublisher<Value, Never> { heard.eraseToAnyPublisher() }

    static subscript(_enclosingInstance tab: Tab, wrapped _: ReferenceWritableKeyPath<Tab, Value>,
                     storage storage: ReferenceWritableKeyPath<Tab, Paced<Value>>) -> Value {
        get { tab[keyPath: storage].value }
        set {
            // In @Published's order: told, then heard, then set.
            tab.services.pace.changing(tab)
            tab[keyPath: storage].heard.send(newValue)
            tab[keyPath: storage].value = newValue
        }
    }
}

extension Browser {
    /// A tab of this window's row, or of a space put away, whose page isn't
    /// on screen: what it says about itself can wait a beat to be drawn.
    func keepsBehind(_ tab: Tab) -> Bool {
        tab.id != activeID && !tab.floating && activeSplit?.contains(tab.id) != true
            && tabDirectory.contains(tab.id)
    }
}
