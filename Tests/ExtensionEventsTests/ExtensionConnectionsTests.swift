import Combine
import ExtensionEvents
import XCTest

@MainActor
final class ExtensionConnectionsTests: XCTestCase {
    @MainActor private final class Port: NSObject, ExtensionConnection {
        let close: PassthroughSubject<Void, Never>
        var closed: AnyPublisher<Void, Never> { close.eraseToAnyPublisher() }
        var endsOnOpen = false
        var openings = 0
        var stops = 0

        init(_ close: PassthroughSubject<Void, Never> = .init()) { self.close = close }

        func listen() {
            openings += 1
            if endsOnOpen { close.send() }
        }

        func disconnect() {
            stops += 1
            close.send()
        }
    }

    func testConnectionsRetainOnlyTheirOwnPortsUntilClosed() {
        let first = ExtensionConnections()
        var second: ExtensionConnections? = ExtensionConnections()
        let closeA = PassthroughSubject<Void, Never>()
        let closeB = PassthroughSubject<Void, Never>()
        weak var a: NSObject?
        weak var b: NSObject?
        do {
            let left = Port(closeA), right = Port(closeB)
            a = left
            b = right
            first.open(left)
            second?.open(right)
        }
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
        closeA.send()
        XCTAssertNil(a)
        XCTAssertNotNil(b)
        second = nil
        XCTAssertNil(b)
        closeB.send()
        withExtendedLifetime(first) {}
    }

    func testSynchronousCloseDuringTheHandshakeReleasesTheConnection() {
        let registry = ExtensionConnections()
        weak var opened: Port?
        do {
            let port = Port()
            port.endsOnOpen = true
            opened = port
            registry.open(port)
            XCTAssertEqual(port.openings, 1)
        }
        withExtendedLifetime(registry) { XCTAssertNil(opened) }
    }

    func testPreviouslyClosedStreamDoesNotStartAnExchange() {
        let registry = ExtensionConnections()
        let port = Port()
        port.close.send(completion: .finished)
        registry.open(port)
        XCTAssertEqual(port.openings, 0)
    }

    func testEndingTheProfileDisconnectsOnlyItsStillOpenPorts() {
        let ended = Port(), active = Port(), sibling = Port()
        let other = ExtensionConnections()
        other.open(sibling)
        var registry: ExtensionConnections? = ExtensionConnections()
        registry?.open(active)
        registry?.open(active)
        registry?.open(ended)
        ended.close.send()
        registry = nil
        XCTAssertEqual(active.openings, 1)
        XCTAssertEqual(active.stops, 1)
        XCTAssertEqual(ended.stops, 0)
        withExtendedLifetime(other) { XCTAssertEqual(sibling.stops, 0) }
    }
}
