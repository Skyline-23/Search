import Combine
import EventDelivery
import Foundation

/// A dismissed sheet restores the row in Settings. Only separation
/// changes the cookies and requires a second read of the stores.
@MainActor
enum SharedSignInQuestion {
    enum Outcome { case cancelled, stopped, separated }

    static func ask(_ sharing: SharedSignIns, _ site: String, of profile: UUID, preferring space: UUID?, questions: WindowQuestions) async -> Outcome {
        let keeper = await sharing.keeperName(for: site, of: profile, preferring: space)
        var options = ["Stop Sharing"]
        if keeper != nil { options.append("Separate Spaces") }
        options.append("Cancel")
        let choice = await questions.choose("Stop sharing \(site)?", detail: unshareDetail(keeper), options: options,
                                      destructive: keeper != nil ? 1 : nil).presentedValue
        switch choice {
        case 0:
            sharing.unshare(site, profile: profile)
            return .stopped
        case 1 where keeper != nil:
            await sharing.separate(site, of: profile, preferring: space)
            return .separated
        default:
            return .cancelled
        }
    }

    private static func unshareDetail(_ keeper: String?) -> String {
        guard let keeper else {
            return "No space is signed in to this site. Turning sharing off keeps the cookies where they are."
        }
        return "The spaces still hold the same sign-in, so signing out in one can sign out the others. Separate Spaces keeps it in \(keeper) and signs the other spaces out; they can then sign in again for their own session."
    }
}
