import AppKit

@MainActor
struct MacPreferenceSystem: PreferenceSystem {
    let root: URL
    let testing: Bool

    func downloads(_ saved: String?) -> URL {
        if testing {
            let folder = root.appendingPathComponent("Downloads", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        return saved.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    var darkAppearance: Bool { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    var canKeepCards: Bool { testing || KeychainShelf.usable }
    var entitledToPasskeys: Bool { Preferences.entitledToPasskeys }
    var spellingCorrection: Bool { NSSpellChecker.isAutomaticSpellingCorrectionEnabled }
    var inlinePredictions: Bool { Preferences.macPredicts }
}
