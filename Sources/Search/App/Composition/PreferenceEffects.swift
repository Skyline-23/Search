import AppKit
import Combine

/// Connect the settings model to the effects owned by the running app.
/// Resolve services only when a setting uses them. The first window may
/// still be starting and reading its preferences here.
extension PreferenceEnvironment {
    private static let agentsMark = SwitchMark(service: "com.officecommun.search.agents")
    private static let addressMark = SwitchMark(service: "com.officecommun.search.scripting.setURL")

    static func application(directory: ProfileDirectory, agents: AgentAccess, windows: Browsers?) -> Self {
        var input = Self(testing: Store.testing, ranBefore: SidebarDefault.ranBefore(in: Store.folder),
                         permitted: permitted, authorize: authorize, forgetAgents: { agents.trust.forgetAll() },
                         downloads: downloads,
                         darkAppearance: { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua },
                         multipleProfiles: { directory.profiles.several },
                         entitledToPasskeys: { Preferences.entitledToPasskeys },
                         spellingCorrection: { NSSpellChecker.isAutomaticSpellingCorrectionEnabled },
                         inlinePredictions: { Preferences.macPredicts })
        input.delivery = input.effects.sink { [weak windows] effect in
            apply(effect, windows: windows)
        }
        return input
    }

    private static func permitted(_ permission: Permission) -> Bool {
        if Store.testing { return true }
        switch permission {
        case .bench: return Bench.Consent.given
        case .agents: return agentsMark.given
        case .setAddress: return addressMark.given
        }
    }

    private static func authorize(_ permission: Permission, _ on: Bool) {
        switch permission {
        case .bench: on ? Bench.Consent.grant() : Bench.Consent.revoke()
        case .agents: on ? agentsMark.grant() : agentsMark.revoke()
        case .setAddress: on ? addressMark.grant() : addressMark.revoke()
        }
    }

    private static func downloads(_ path: String?) -> URL {
        if Store.testing {
            let folder = Store.folder.appendingPathComponent("Downloads", isDirectory: true)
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
        case .spotify(let value): SpotifyPlayer.shared.setEnabled(value)
        case .scrollbars(let value): Scrollbars.fade = value
        case .screenshots(let value): Screenshots.shared.watch(value)
        case .cookies(let value): Store.keepsSignIns = value
        case .https(let value): HTTPSFirst.on = value
        case .clickIDs(let value): ClickIDs.on = value
        case .contacts(let value): FormRelay.contacts = value
        case .cards(let value): FormRelay.cards = value
        case .autoScroll(let value): AutoScroll.on = value
        case .videoKeys(let value): VideoKeys.on = value
        case .wheelGlide(let value): WheelGlide.on = value
        case .instant(let value): Motion.instant = value
        case .hover(let value): HoveredLink.on = value
        case .flicks(let value): Float.flicks = value
        case .minimizes(let value): Float.minimizes = value
        case .followCookies: Shared.directory.websites.all.forEach(Store.followCookies)
        case .forgetPasswords: Vault.FillProof.forget()
        case .forgetCards: CardProof.forget()
        case .autocorrect(let value): Preferences.switchWebKit(autocorrect: value)
        case .initialAutocorrect(let value): Preferences.tellWebKit(autocorrect: value)
        case .predictions(let value): Preferences.tellWebKit(inlinePredictions: value, in: .standard)
        case .inspectors: Browser.coatOpenInspectors(in: windows?.all ?? [])
        case .fullScreen: InWindowFullScreen.updatePages()
        case .installUpdates: Updater.shared.install()
        case .unmerge: windows?.unmerge()
        case .substitutions: Substitution.register()
        }
    }
}
