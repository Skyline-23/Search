import Combine
import Foundation

/// Permission reads must never create an approval. Only an explicit change
/// can write a mark and it takes effect before the setting returns.
@MainActor
protocol PreferencePermissions {
    func permitted(_ permission: PreferenceEnvironment.Permission) -> Bool
    func authorize(_ permission: PreferenceEnvironment.Permission, _ on: Bool)
}

/// Read at the click. System Settings can change while a window is open.
@MainActor
protocol TitleBarPreferences {
    var titleBarDoubleClick: String? { get }
}

@MainActor
protocol PreferenceSystem: TitleBarPreferences {
    func downloads(_ saved: String?) -> URL
    var darkAppearance: Bool { get }
    var canKeepCards: Bool { get }
    var entitledToPasskeys: Bool { get }
    var spellingCorrection: Bool { get }
    var substitutions: any TextSubstituting { get }
    var inlinePredictions: Bool { get }
}

/// The profile list loads on first access. Reading the other settings must
/// not open it, and the answer can change after launch.
@MainActor
protocol ProfileCounting {
    var several: Bool { get }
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
    var system: any PreferenceSystem
    let profiles: (any ProfileCounting)?
    var appearanceChanges: AnyPublisher<Void, Never>?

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
