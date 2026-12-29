import Foundation

/// Inputs that cannot be read from the preference domain. Checking an
/// existing approval and recording an explicit user choice are distinct
/// operations. A reload of the appearance keys can do neither.
@MainActor
struct PreferenceEnvironment {
    enum Permission { case bench, agents, setAddress }

    let testing: Bool
    let ranBefore: Bool
    var permitted: (Permission) -> Bool
    var authorize: (Permission, Bool) -> Void
    var forgetAgents: () -> Void
    var downloads: (String?) -> URL
    var darkAppearance: () -> Bool
    var multipleProfiles: () -> Bool
    var entitledToPasskeys: () -> Bool
    var spellingCorrection: () -> Bool
    var inlinePredictions: () -> Bool
    var apply: (Effect) -> Void

    /// Typed outputs, delivered synchronously. Some must reach WebKit
    /// before the first page exists. Changes to the same setting later
    /// may require updating open pages or windows as well.
    enum Effect {
        case initialAppearance(Look)
        case appearance(Look)
        case spotify(Bool)
        case scrollbars(Bool)
        case pageLimit
        case stopMIDI
        case screenshots(Bool)
        case titles(Bool)
        case cookies(Bool)
        case privacySignal(Bool)
        case https(Bool)
        case clickIDs(Bool)
        case passkeys(Bool)
        case contacts(Bool)
        case cards(Bool)
        case darkPages(Bool)
        case styles(Bool)
        case scripts(Bool)
        case autoScroll(Bool)
        case videoKeys(Bool)
        case meetPiP(Bool)
        case wheelGlide(Bool)
        case bounce(Bool)
        case instant(Bool)
        case snappy(Bool)
        case swipeTaps(Bool)
        case hover(Bool)
        case history(Bool)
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
        case frameRate(FastPages)
        case backspace
        case tabLinks
        case mediaKeys
        case pictureInPicture
        case forgetPanel
        case fullScreen
        case installUpdates
        case unmerge
        case skippedCalendars([String])
        case meetings(Bool)
        case substitutions
    }
}
