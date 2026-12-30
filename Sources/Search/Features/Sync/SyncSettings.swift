import FolderSync
import Foundation

/// Bridge the portable file keys to the preferences of this application.
/// Each key is bound exactly once for both directions. Adding a file key
/// requires choosing its codec and destination here.
enum SyncSettings {
    static let known = Set(FolderSetting.allCases.map(\.rawValue))

    @MainActor private protocol Field {
        func read(_ prefs: Preferences) -> String?
        func write(_ text: String, to prefs: Preferences)
    }

    private struct Coded<T: Codable & Equatable>: Field {
        let path: ReferenceWritableKeyPath<Preferences, T>

        func read(_ prefs: Preferences) -> String? { SyncMerge.text(prefs[keyPath: path]) }

        func write(_ text: String, to prefs: Preferences) {
            guard let value = SyncMerge.value(T.self, text), prefs[keyPath: path] != value else { return }
            prefs[keyPath: path] = value
        }
    }

    private struct Raw<T: RawRepresentable & Equatable>: Field where T.RawValue: Codable {
        let path: ReferenceWritableKeyPath<Preferences, T>

        func read(_ prefs: Preferences) -> String? { SyncMerge.text(prefs[keyPath: path].rawValue) }

        func write(_ text: String, to prefs: Preferences) {
            guard let raw = SyncMerge.value(T.RawValue.self, text), let value = T(rawValue: raw),
                  prefs[keyPath: path] != value else { return }
            prefs[keyPath: path] = value
        }
    }

    @MainActor private static func field(_ setting: FolderSetting) -> any Field {
        switch setting {
        case .look: Raw(path: \.look)
        case .glyph: Raw(path: \.glyph)
        case .engine: Raw(path: \.engine)
        case .customEngine: Coded(path: \.customEngine)
        case .customSuggest: Coded(path: \.customSuggest)
        case .engineSuggests: Coded(path: \.engineSuggests)
        case .keywords: Coded(path: \.keywords)
        case .usesSpaces: Coded(path: \.usesSpaces)
        case .listsPins: Coded(path: \.listsPins)
        case .pinsGoHome: Coded(path: \.pinsGoHome)
        case .tabLife: Raw(path: \.tabLife)
        case .newTabPlace: Raw(path: \.newTabPlace)
        case .showsTabShortcuts: Coded(path: \.showsTabShortcuts)
        case .shielded: Coded(path: \.shielded)
        case .removesClickIDs: Coded(path: \.removesClickIDs)
        case .sendsPrivacySignal: Coded(path: \.sendsPrivacySignal)
        case .bookmarksBar: Coded(path: \.bookmarksBar)
        case .bookmarksInSidebar: Coded(path: \.bookmarksInSidebar)
        case .confirmsQuit: Coded(path: \.confirmsQuit)
        }
    }

    @MainActor static func items(_ prefs: Preferences, agreed: [String: String] = [:]) -> [String: String] {
        var out: [String: String] = [:]
        for setting in FolderSetting.allCases {
            if setting.keepsAgreementUntilChosen, prefs.store.object(forKey: setting.rawValue) == nil,
               let held = agreed[setting.item] {
                out[setting.item] = held
            } else {
                out[setting.item] = field(setting).read(prefs)
            }
        }
        return out
    }

    @MainActor static func apply(_ live: [String: String], to prefs: Preferences) {
        for setting in FolderSetting.allCases {
            guard let text = live[setting.item],
                  setting.acceptsChange(includingRetired: prefs.acceptsRetiredSync) else { continue }
            field(setting).write(text, to: prefs)
        }
    }
}
