import AppKit
import Combine

extension SwitchMark: SwitchApproval {}

@MainActor
private struct PreferenceApprovals: PreferencePermissions {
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

extension ProfileDirectory: ProfileCounting {
    var several: Bool { profiles.several }
}

/// Connect the settings model to the effects owned by the running app.
/// Resolve services only when a setting uses them. The first window may
/// still be starting and reading its preferences here.
extension PreferenceEnvironment {
    static func application(folder: URL, directory: ProfileDirectory, motion: any Motion.System,
                            agents: AgentAccess, bench: any SwitchApproval, windows: Browsers?) -> Self {
        let approvals = PreferenceApprovals(bench: bench)
        let system = MacPreferenceSystem(root: folder, testing: Store.testing)
        var input = Self(homeImages: HomeImages(folder: folder.appendingPathComponent("Theme", isDirectory: true)),
                         motion: motion,
                         testing: Store.testing, ranBefore: SidebarDefault.ranBefore(in: folder),
                         permissions: approvals,
                         system: system,
                         profiles: directory, appearanceChanges: system.appearanceChanges)
        input.delivery = input.effects.sink { [weak windows] effect in
            apply(effect, text: system.text, agents: agents, windows: windows)
        }
        return input
    }

    private static func apply(_ effect: Effect, text: MacTextPreferences, agents: AgentAccess, windows: Browsers?) {
        switch effect {
        case .initialAppearance(let value): NSApplication.shared.appearance = value.appearance
        case .appearance(let value): value.apply()
        case .iCloudSync(let enabled):
            guard let cloud = windows?.synchronization.cloud else { return }
            enabled ? cloud.turnOnOrWait() : cloud.turnOff()
        case .spotify(let value): windows?.spotify.setEnabled(value)
        case .forgetAgents: agents.trust.forgetAll()
        case .forgetPasswords: windows?.passwordProtection.forget()
        case .forgetCards: windows?.cardKeeper.proof.forget()
        case .autocorrect(let value): text.switchAutocorrect(value, page: windows?.pageServices.views.allObjects.first)
        case .initialAutocorrect(let value): text.setAutocorrect(value)
        case .predictions(let value): text.setPredictions(value)
        case .inspectors: Browser.coatOpenInspectors(in: windows?.all ?? [])
        case .installUpdates: windows?.updater.install()
        case .unmerge: windows?.unmerge()
        case .substitutions: text.register()
        }
    }
}
