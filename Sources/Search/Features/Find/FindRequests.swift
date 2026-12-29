import Foundation

/// One request to the page at a time. Intermediate edits replace the
/// queued search. Repeated Next and Previous commands combine into one
/// offset relative to the selection on the page.
struct FindRequests: Sendable {
    struct Spec: Equatable, Sendable {
        let tab: UUID
        let query: String
        let matchCase: Bool
        let wholeWords: Bool
    }

    struct Request: Sendable {
        fileprivate let id: UInt64
        let generation: UInt64
        let spec: Spec
        let steps: Int
    }

    private(set) var spec: Spec?
    private(set) var generation: UInt64 = 0
    private var sequence: UInt64 = 0
    private var inFlight: UInt64?
    private var fresh = false
    private var steps = 0

    var busy: Bool { inFlight != nil || fresh || steps != 0 }

    mutating func enqueue(_ query: Spec, newPage: Bool, forward: Bool) {
        if spec != query || newPage {
            generation &+= 1
            spec = query
            fresh = true
            steps = 0
        } else {
            steps += forward ? 1 : -1
        }
    }

    mutating func next() -> Request? {
        guard inFlight == nil, let spec, fresh || steps != 0 else { return nil }
        sequence &+= 1
        inFlight = sequence
        fresh = false
        defer { steps = 0 }
        return Request(id: sequence, generation: generation, spec: spec, steps: steps)
    }

    /// Only the corresponding reply can free the slot. A reply to an
    /// earlier generation can free it without updating the current result.
    mutating func finish(_ request: Request) -> Bool {
        guard inFlight == request.id else { return false }
        inFlight = nil
        return true
    }

    func isCurrent(_ request: Request) -> Bool {
        generation == request.generation && spec == request.spec
    }

    mutating func reset() {
        generation &+= 1
        inFlight = nil
        fresh = false
        spec = nil
        steps = 0
    }
}
