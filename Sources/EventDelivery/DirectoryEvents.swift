import Combine
import Darwin
import Foundation

/// Open on the file worker that already has access to the directory.
/// Dropping an unused result closes it, including after a cancelled read.
package struct DirectoryEvents: Sendable {
    package enum Change: Sendable {
        case contents
        case relocated
    }

    let handle: FileHandle

    package init?(at directory: URL) {
        guard directory.isFileURL else { return nil }
        let descriptor = open(directory.path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY)
        guard descriptor >= 0 else { return nil }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// A client with no pending file operation opens off the main queue.
    /// Request a first refresh after registration to include changes that
    /// landed between its initial read and the start of observation.
    package static func refreshes(at directory: URL) -> AnyPublisher<Void, Never> {
        Just(directory)
            .subscribe(on: DispatchQueue.global(qos: .utility))
            .compactMap(DirectoryEvents.init(at:))
            .receive(on: DispatchQueue.main)
            .flatMap { $0.publisher(refreshOnStart: true) }
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    package var changes: AnyPublisher<Change, Never> { publisher(refreshOnStart: false) }

    /// Each subscriber owns its dispatch source. Retain the descriptor
    /// until the last source finishes cancellation, even if a subscriber
    /// stops watching in response to the directory moving.
    private func publisher(refreshOnStart: Bool) -> AnyPublisher<Change, Never> {
        Deferred { [handle] in
            let events = WorkerEvents<Change>()
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: handle.fileDescriptor,
                                                                   eventMask: [.write, .rename, .delete],
                                                                   queue: .main)
            if refreshOnStart {
                source.setRegistrationHandler { events.send(.contents) }
            }
            source.setEventHandler { [weak source] in
                guard let flags = source?.data else { return }
                events.send(flags.intersection([.rename, .delete]).isEmpty ? .contents : .relocated)
            }
            source.setCancelHandler { withExtendedLifetime(handle) {} }
            return events.publisher.handleEvents(receiveSubscription: { _ in source.resume() },
                                                 receiveCancel: { source.cancel() })
        }.eraseToAnyPublisher()
    }
}
