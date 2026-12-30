import AppKit
import Combine
import EventDelivery
import Security

@MainActor
struct MacPreferenceSystem: PreferenceSystem {
    let root: URL
    let testing: Bool
    let text = MacTextPreferences(defaults: .standard)
    var substitutions: any TextSubstituting { text }

    var appearanceChanges: AnyPublisher<Void, Never> {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return DirectoryEvents.refreshes(at: home.appendingPathComponent("Library/Preferences", isDirectory: true))
    }

    func downloads(_ saved: String?) -> URL {
        if testing {
            let folder = root.appendingPathComponent("Downloads", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        return saved.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    var titleBarDoubleClick: String? { UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") }
    var darkAppearance: Bool { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    var canKeepCards: Bool { testing || KeychainShelf.usable }

    /// Asked of the running process's own signature, which is the only thing
    /// that decides it — a profile file in the bundle proves nothing on its
    /// own, and an ad-hoc build has neither.
    var entitledToPasskeys: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.web-browser.public-key-credential" as CFString, nil
        )
        return (value as? Bool) == true
    }

    var spellingCorrection: Bool { NSSpellChecker.isAutomaticSpellingCorrectionEnabled }
    var inlinePredictions: Bool { text.macPredicts }
}
