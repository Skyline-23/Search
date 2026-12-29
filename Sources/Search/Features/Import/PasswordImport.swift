import Foundation

protocol PasswordReading: Sendable {
    func read(profile: String?) throws -> Chromium.Found
}

protocol PasswordSaving: Sendable {
    func save(_ login: Login) -> Bool
}

/// Keep the source and destination on the same worker. The UI receives
/// counts and excluded sites without taking ownership of the logins.
struct PasswordImport: Sendable {
    struct Receipt: Sendable, Equatable {
        let read: Int
        let kept: Int
        let skipped: Int
        let undecrypted: Int
        let never: Set<String>
    }

    let queue: DispatchQueue

    init(queue: DispatchQueue = DispatchQueue(label: "Search.PasswordImport", qos: .userInitiated)) {
        self.queue = queue
    }

    func run(from source: any PasswordReading, profile: String?,
             to destination: any PasswordSaving) async -> Result<Receipt, Error> {
        await withCheckedContinuation { done in
            queue.async {
                done.resume(returning: Result {
                    let found = try source.read(profile: profile)
                    var kept = 0
                    for login in found.logins where destination.save(login) { kept += 1 }
                    return Receipt(read: found.logins.count, kept: kept, skipped: found.skipped,
                                   undecrypted: found.undecrypted, never: Set(found.never))
                })
            }
        }
    }
}
