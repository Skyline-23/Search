import Combine
import CoreLocation
import WebKit

// Where you are, for a page you let ask.
//
// Answering a page's question (Browser.askedForLocation) is only half of it.
// On the Mac, WebKit then asks the app for the position through a C provider
// set on the process pool's geolocation manager, and without one it asks
// nobody: the page you allowed waits out its timeout, and macOS never hears
// of Search — it was missing from System Settings › Location Services (#387).
// Safari and other WebKit browsers on the Mac bring a provider of their own,
// and so does Search, here.
//
// CoreLocation is touched only when WebKit starts updating, which it does
// only after a page has been allowed, in Search's own card or by an Always
// allow you gave that site earlier. So macOS's question comes after yours,
// never at launch. A test run never touches CoreLocation at all: the page is
// told its position can't be found.
//
// Its functions are exported but not declared anywhere Swift can see, so
// they are looked up by name; if one is missing, no provider is set and
// pages get no position, as before.

private typealias Ref = UnsafeRawPointer

/// WebKit's geolocation functions, each looked up by name.
private struct GeolocationC {
    let manager: @convention(c) (Ref) -> Ref?
    let setProvider: @convention(c) (Ref, UnsafeRawPointer) -> Void
    /// timestamp (s since 1970), latitude, longitude, accuracy (m), then
    /// altitude, its accuracy, heading and speed, each after a "provided" flag.
    let position: @convention(c) (Double, Double, Double, Double, Bool, Double, Bool, Double, Bool, Double, Bool, Double) -> Ref?
    let changed: @convention(c) (Ref, Ref) -> Void
    let failed: @convention(c) (Ref) -> Void
    let release: @convention(c) (Ref) -> Void

    static let loaded: GeolocationC? = {
        let webkit = dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW)
        func f<T>(_ name: String) -> T? { dlsym(webkit, name).map { unsafeBitCast($0, to: T.self) } }
        guard let manager: @convention(c) (Ref) -> Ref? = f("WKContextGetGeolocationManager"),
              let setProvider: @convention(c) (Ref, UnsafeRawPointer) -> Void = f("WKGeolocationManagerSetProvider"),
              let position: @convention(c) (Double, Double, Double, Double, Bool, Double, Bool, Double, Bool, Double, Bool, Double) -> Ref?
                = f("WKGeolocationPositionCreate_b"),
              let changed: @convention(c) (Ref, Ref) -> Void = f("WKGeolocationManagerProviderDidChangePosition"),
              let failed: @convention(c) (Ref) -> Void = f("WKGeolocationManagerProviderDidFailToDeterminePosition"),
              let release: @convention(c) (Ref) -> Void = f("WKRelease")
        else { return nil }
        return GeolocationC(manager: manager, setProvider: setProvider, position: position, changed: changed,
                            failed: failed, release: release)
    }()
}

@MainActor
package protocol LocationSource {
    func makeLocator() -> any Locating
}

package struct SystemLocationSource: LocationSource {
    package init() {}

    package func makeLocator() -> any Locating { CoreLocator() }
}

package enum LocationEvent {
    case authorization
    case found(CLLocation)
    case failed(Error)
}

/// What stands in for CoreLocation: the Mac's, or a test's.
@MainActor
package protocol Locating: AnyObject {
    var status: CLAuthorizationStatus { get }
    var precise: Bool { get set }
    /// macOS's own question. Only ever called while a page you allowed is
    /// waiting for its position.
    func ask()
    func start()
    func stop()
    var events: AnyPublisher<LocationEvent, Never> { get }
}

/// CoreLocation itself, made the first time a page you allowed wants a position.
@MainActor
final class CoreLocator: NSObject, Locating, @MainActor CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let updates = PassthroughSubject<LocationEvent, Never>()
    var events: AnyPublisher<LocationEvent, Never> { updates.eraseToAnyPublisher() }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    var status: CLAuthorizationStatus { manager.authorizationStatus }
    var precise: Bool {
        get { manager.desiredAccuracy == kCLLocationAccuracyBest }
        set { manager.desiredAccuracy = newValue ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters }
    }
    func ask() { manager.requestWhenInUseAuthorization() }
    func start() { manager.startUpdatingLocation() }
    func stop() { manager.stopUpdatingLocation() }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { updates.send(.authorization) }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let last = locations.last { updates.send(.found(last)) }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { updates.send(.failed(error)) }
}

@MainActor
package final class SiteLocation {
    private let source: (any LocationSource)?
    private var locator: (any Locating)?
    private var updates: AnyCancellable?
    private var waiting = false
    private var precise = false
    private var told = false
    private let refusals = PassthroughSubject<Void, Never>()
    package var refused: AnyPublisher<Void, Never> { refusals.eraseToAnyPublisher() }

    package init(source: (any LocationSource)?) { self.source = source }

    // WebKit owns a geolocation manager per pool. Its client pointer does
    // not retain Swift objects, so let the same pool keep its provider
    // throughout its lifetime. A late update cannot use a dead manager.
    private weak var provider: WebKitProvider<SiteLocation>?
    private var pool: WKProcessPool? { provider?.pool }

    package func provide(_ pool: WKProcessPool) {
        guard provider == nil, let api = GeolocationC.loaded,
              let manager = api.manager(UnsafeRawPointer(Unmanaged.passUnretained(pool).toOpaque())) else { return }
        // WKGeolocationProviderV1: version, clientInfo and three C callbacks.
        let start: @convention(c) (Ref?, Ref?) -> Void = { _, client in
            SiteLocation.dispatch(.start, to: client)
        }
        let stop: @convention(c) (Ref?, Ref?) -> Void = { _, client in
            SiteLocation.dispatch(.stop, to: client)
        }
        let accuracy: @convention(c) (Ref?, Bool, Ref?) -> Void = { _, on, client in
            SiteLocation.dispatch(.accuracy(on), to: client)
        }
        let client = WebKitProvider(self, in: pool, version: 1, callbacks: [
            unsafeBitCast(start, to: UnsafeRawPointer.self),
            unsafeBitCast(stop, to: UnsafeRawPointer.self),
            unsafeBitCast(accuracy, to: UnsafeRawPointer.self)
        ])
        provider = client
        api.setProvider(manager, client.table)
    }

    private enum Request: Sendable { case start, stop, accuracy(Bool) }

    nonisolated private static func dispatch(_ request: Request, to client: Ref?) {
        guard let link = WebKitProvider<SiteLocation>.client(client) else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { link.owner?.receive(request) }
        } else {
            DispatchQueue.main.async { link.owner?.receive(request) }
        }
    }

    private func receive(_ request: Request) {
        guard pool != nil else { return }
        switch request {
        case .start: start()
        case .stop: stop()
        case .accuracy(let on): setPrecise(on)
        }
    }

    // MARK: - WebKit's calls

    func start() {
        waiting = true
        told = false
        if locator == nil {
            locator = source?.makeLocator()
            updates = locator?.events.sink { [weak self] event in
                guard let self, self.waiting else { return }
                switch event {
                case .authorization: self.statusChanged()
                case .found(let place): self.found(place)
                case .failed(let error): self.failed(error)
                }
            }
        }
        guard let locator else { return fail() }
        locator.precise = precise
        switch locator.status {
        case .notDetermined: locator.ask()
        case .denied, .restricted: refuse()
        default: locator.start()
        }
    }

    func stop() {
        waiting = false
        locator?.stop()
    }

    func setPrecise(_ on: Bool) {
        precise = on
        locator?.precise = on
    }

    // MARK: - CoreLocation's answers

    private func statusChanged() {
        guard waiting, let locator else { return }
        switch locator.status {
        case .notDetermined: break
        case .denied, .restricted: refuse()
        default: locator.start()
        }
    }

    private func found(_ place: CLLocation) {
        guard waiting, let pool, let c = GeolocationC.loaded,
              let manager = c.manager(UnsafeRawPointer(Unmanaged.passUnretained(pool).toOpaque())) else { return }
        defer { withExtendedLifetime(pool) {} }
        let altitude = place.verticalAccuracy >= 0
        let heading = place.course >= 0
        let speed = place.speed >= 0
        guard let position = c.position(place.timestamp.timeIntervalSince1970,
                                        place.coordinate.latitude, place.coordinate.longitude, max(place.horizontalAccuracy, 0),
                                        altitude, place.altitude, altitude, place.verticalAccuracy,
                                        heading, place.course, speed, place.speed) else { return }
        defer { c.release(position) }
        c.changed(manager, position)
    }

    private func failed(_ error: Error) {
        // Not known yet is CoreLocation still looking: it keeps trying.
        if (error as? CLError)?.code == .locationUnknown { return }
        if (error as? CLError)?.code == .denied { return refuse() }
        fail()
    }

    /// macOS said no, now or before: the page is told, and you once.
    private func refuse() {
        if !told { told = true; refusals.send() }
        fail()
    }

    private func fail() {
        guard waiting, let pool, let c = GeolocationC.loaded,
              let manager = c.manager(UnsafeRawPointer(Unmanaged.passUnretained(pool).toOpaque())) else { return }
        withExtendedLifetime(pool) { c.failed(manager) }
    }
}
