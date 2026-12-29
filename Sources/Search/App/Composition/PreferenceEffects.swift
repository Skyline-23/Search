import AppKit
import Combine

extension SwitchMark: SwitchApproval {}

@MainActor
private struct PreferenceApprovals {
    /// Whether the bench was switched on in Settings, by you. The setting
    /// itself lives in the defaults, which any program you run can write; on
    /// its own it opens nothing. The switch also leaves a mark in the
    /// keychain — its data protection half, where only apps signed as Search
    /// with its profile can read or write, under the app's own access group —
    /// and without the mark the setting is put back to off at launch, with a
    /// word about it. Test runs keep the setting alone: their worlds hold
    /// nothing of yours, and scripts set them up with a defaults write.
    let bench: any SwitchApproval
    private let agentsMark = SwitchMark(service: "com.officecommun.search.agents")
    private let addressMark = SwitchMark(service: "com.officecommun.search.scripting.setURL")

    typealias Permission = PreferenceEnvironment.Permission

    func permitted(_ permission: Permission) -> Bool {
        if Store.testing { return true }
        switch permission {
        case .bench: return bench.given
        case .agents: return agentsMark.given
        case .setAddress: return addressMark.given
        }
    }

    func authorize(_ permission: Permission, _ on: Bool) {
        switch permission {
        case .bench: on ? bench.grant() : bench.revoke()
        case .agents: on ? agentsMark.grant() : agentsMark.revoke()
        case .setAddress: on ? addressMark.grant() : addressMark.revoke()
        }
    }
}

/// Connect the settings model to the effects owned by the running app.
/// Resolve services only when a setting uses them. The first window may
/// still be starting and reading its preferences here.
extension PreferenceEnvironment {
    static func application(folder: URL, directory: ProfileDirectory, agents: AgentAccess,
                            bench: any SwitchApproval, windows: Browsers?) -> Self {
        let approvals = PreferenceApprovals(bench: bench)
        var input = Self(homeImages: HomeImages(folder: folder.appendingPathComponent("Theme", isDirectory: true)),
                         motion: .init(reduceMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
                                       conservePower: {
                                           let system = ProcessInfo.processInfo
                                           return system.isLowPowerModeEnabled || system.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                                       }),
                         testing: Store.testing, ranBefore: SidebarDefault.ranBefore(in: folder),
                         permitted: approvals.permitted, authorize: approvals.authorize,
                         forgetAgents: { agents.trust.forgetAll() },
                         downloads: { downloads($0, under: folder) },
                         darkAppearance: { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua },
                         multipleProfiles: { directory.profiles.several },
                         canKeepCards: { Store.testing || KeychainShelf.usable },
                         entitledToPasskeys: { Preferences.entitledToPasskeys },
                         spellingCorrection: { NSSpellChecker.isAutomaticSpellingCorrectionEnabled },
                         inlinePredictions: { Preferences.macPredicts })
        input.delivery = input.effects.sink { [weak windows] effect in
            apply(effect, windows: windows)
        }
        return input
    }

    private static func downloads(_ path: String?, under root: URL) -> URL {
        if Store.testing {
            let folder = root.appendingPathComponent("Downloads", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        return path.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    private static func apply(_ effect: Effect, windows: Browsers?) {
        switch effect {
        case .initialAppearance(let value): NSApplication.shared.appearance = value.appearance
        case .appearance(let value): value.apply()
        case .iCloudSync(let enabled):
            guard let cloud = windows?.synchronization.cloud else { return }
            enabled ? cloud.turnOnOrWait() : cloud.turnOff()
        case .spotify(let value): windows?.spotify.setEnabled(value)
        case .scrollbars(let value): Scrollbars.fade = value
        case .wheelGlide(let value): WheelGlide.on = value
        case .forgetPasswords: windows?.passwordProtection.forget()
        case .forgetCards: windows?.cardKeeper.proof.forget()
        case .autocorrect(let value): Preferences.switchWebKit(autocorrect: value, page: windows?.pageServices.views.allObjects.first)
        case .initialAutocorrect(let value): Preferences.tellWebKit(autocorrect: value)
        case .predictions(let value): Preferences.tellWebKit(inlinePredictions: value, in: .standard)
        case .inspectors: Browser.coatOpenInspectors(in: windows?.all ?? [])
        case .installUpdates: windows?.updater.install()
        case .unmerge: windows?.unmerge()
        case .substitutions: Substitution.register()
        }
    }
}
