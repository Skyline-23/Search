import Combine
import WebKit

/// Transient field and offer state belongs to one window. The provider
/// connections have separate lifetimes.
@MainActor
final class CredentialSession {
    final class FillRequest {
        var proof: AnyCancellable?
    }
    var filling: FillRequest?
    var copying: AnyCancellable?
    var removing: AnyCancellable?

    func cancelProofs() {
        filling = nil
        copying = nil
        removing = nil
    }

    var offerRevision = 0
    var appleOfferExpiry: UUID?
    /// The offer's row or its ✕ was clicked: not counted as unanswered.
    var offerAnswered = false
    /// Where "Use your Apple passwords?" was offered and answered
    /// (ApplePasswordsOffer). A test gives its own.
    var appleOffer: ApplePasswordsOffer
    /// Set once you have picked, so the list doesn't come straight back for
    /// the box you are still in. Cleared when the caret leaves the boxes.
    var pickedInto: Tab.ID?
    /// The list is taken down a beat after the caret leaves, not the same
    /// instant: clicking a row can take the caret out of the page first, and
    /// a list that vanished on the way down would never be clicked.
    var lowering: DispatchWorkItem?
    /// The page whose accounts were last looked up for the box the caret is
    /// in. The box reports where it is on every frame of a scroll so the
    /// list can follow it; the keychain is asked once per box, not per frame.
    var looked: (tab: Tab.ID, host: String, clear: Bool, name: Bool, wide: Bool, code: Bool, fill: Tab.Fill?)?
    /// The frame `looked` was for, as CardGate names it ("page" for the
    /// page itself): a card box in a payment frame numbers its boxes from 1
    /// as the page does, and must not be taken for the page's.
    var lookedFrame = "page"
    /// The sign-in box the caret is in, for a list that changes while it is
    /// there: the page's passkeys arrive when they arrive.
    var field: (tab: Tab.ID, spot: CGRect, passwords: Bool, name: Bool, code: Bool)?
    /// Counts the boxes Apple Passwords was asked about: an answer for a box
    /// the caret has left since is dropped.
    var appleAsk = 0
    var pairingWatch: AnyCancellable?

    init(settings: UserDefaults) { appleOffer = ApplePasswordsOffer(store: settings) }
}
