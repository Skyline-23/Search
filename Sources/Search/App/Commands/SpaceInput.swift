import AppKit

/// The production application listens to local events once. Other window
/// registries can drive their own gestures without intercepting AppKit input.
struct SpaceInput {
    typealias Handler = @MainActor (NSEvent) -> Bool
    typealias Cancel = @MainActor @Sendable () -> Void
    let observe: @MainActor (@escaping Handler) -> Cancel

    static let application = SpaceInput { handle in
        let mask: NSEvent.EventTypeMask = [
            .scrollWheel, .otherMouseDown, .swipe, .keyDown, .leftMouseDown,
            .rightMouseDown, .tabletProximity, .mouseMoved
        ]
        let token = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated { handle(event) } ? nil : event
        }
        return { if let token { NSEvent.removeMonitor(token) } }
    }
}
