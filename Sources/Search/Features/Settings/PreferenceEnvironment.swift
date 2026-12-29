import Combine
import Foundation

/// Inputs that cannot be read from the preference domain. Checking an
/// existing approval and recording an explicit user choice are distinct
/// operations. A reload of the appearance keys can do neither.
@MainActor
struct PreferenceEnvironment {
    enum Permission { case bench, agents, setAddress }

    let testing: Bool
    let ranBefore: Bool
    /// Tests can model a new installation without hiding existing choices
    /// from other applications in the same process.
    var readsEarlierChoices = true
    var permitted: (Permission) -> Bool
    var authorize: (Permission, Bool) -> Void
    var forgetAgents: () -> Void
    var downloads: (String?) -> URL
    var darkAppearance: () -> Bool
    var multipleProfiles: () -> Bool
    var entitledToPasskeys: () -> Bool
    var spellingCorrection: () -> Bool
    var inlinePredictions: () -> Bool
    /// An owner observes only the events from its own preferences.
    /// Delivery stays synchronous so the effect follows the stored change.
    let effects = PassthroughSubject<Effect, Never>()
    var delivery: AnyCancellable?

    /// Typed outputs, delivered synchronously. Some must reach WebKit
    /// before the first page exists. Changes to the same setting later
    /// may require updating open pages or windows as well.
    enum Effect {
        case initialAppearance(Look)
        case appearance(Look)
        case spotify(Bool)
        case iCloudSync(Bool)
        case scrollbars(Bool)
        case screenshots(Bool)
        case cookies(Bool)
        case https(Bool)
        case clickIDs(Bool)
        case contacts(Bool)
        case cards(Bool)
        case autoScroll(Bool)
        case videoKeys(Bool)
        case wheelGlide(Bool)
        case instant(Bool)
        case hover(Bool)
        case flicks(Bool)
        case minimizes(Bool)
        case followCookies
        case portal(Bool)
        case forgetPasswords
        case forgetCards
        case autocorrect(Bool)
        case initialAutocorrect(Bool)
        case predictions(Bool?)
        case inspectors
        case fullScreen
        case installUpdates
        case unmerge
        case skippedCalendars([String])
        case meetings(Bool)
        case substitutions
    }
}
