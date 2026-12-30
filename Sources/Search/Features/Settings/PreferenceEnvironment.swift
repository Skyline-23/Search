import Combine
import Foundation

/// Permission reads must never create an approval. Only an explicit change
/// can write a mark and it takes effect before the setting returns.
@MainActor
protocol PreferencePermissions {
    func permitted(_ permission: PreferenceEnvironment.Permission) -> Bool
    func authorize(_ permission: PreferenceEnvironment.Permission, _ on: Bool)
}

/// Inputs that cannot be read from the preference domain. Checking an
/// existing approval and recording an explicit user choice are distinct
/// operations. A reload of the appearance keys can do neither.
@MainActor
struct PreferenceEnvironment {
    enum Permission { case bench, agents, setAddress }

    let homeImages: HomeImages
    var motion: any Motion.System
    let testing: Bool
    let ranBefore: Bool
    /// Tests can model a new installation without hiding existing choices
    /// from other applications in the same process.
    var readsEarlierChoices = true
    var permissions: any PreferencePermissions
    var downloads: (String?) -> URL
    var darkAppearance: () -> Bool
    var multipleProfiles: () -> Bool
    var canKeepCards: () -> Bool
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
        case forgetPasswords
        case forgetAgents
        case forgetCards
        case autocorrect(Bool)
        case initialAutocorrect(Bool)
        case predictions(Bool?)
        case inspectors
        case installUpdates
        case unmerge
        case substitutions
    }
}
