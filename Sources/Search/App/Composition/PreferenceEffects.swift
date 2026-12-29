import AppKit

extension Preferences {
    convenience init() {
        self.init(store: Store.settings, environment: .live)
    }
}

/// Connect the settings model to the effects owned by the running app.
/// Resolve services only when a setting uses them. The first window may
/// still be starting and reading its preferences here.
extension PreferenceEnvironment {
    private static let agentsMark = SwitchMark(service: "com.officecommun.search.agents")
    private static let addressMark = SwitchMark(service: "com.officecommun.search.scripting.setURL")

    static var live: Self {
        Self(testing: Store.testing, ranBefore: SidebarDefault.ranBefore(in: Store.folder),
             permitted: permitted, authorize: authorize, forgetAgents: { AgentTrust.shared.forgetAll() },
             downloads: downloads,
             darkAppearance: { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua },
             multipleProfiles: { Profiles.shared.several },
             entitledToPasskeys: { Preferences.entitledToPasskeys },
             spellingCorrection: { NSSpellChecker.isAutomaticSpellingCorrectionEnabled },
             inlinePredictions: { Preferences.macPredicts }, apply: apply)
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

    private static func apply(_ effect: Effect) {
        switch effect {
        case .initialAppearance(let value): NSApplication.shared.appearance = value.appearance
        case .appearance(let value): value.apply()
        case .spotify(let value): SpotifyPlayer.shared.setEnabled(value)
        case .scrollbars(let value): Scrollbars.fade = value
        case .pageLimit: PageLimit.follow()
        case .stopMIDI: WebMIDI.endAll()
        case .screenshots(let value): Screenshots.shared.watch(value)
        case .titles(let value): TidyTitles.turned(value)
        case .cookies(let value): Store.keepsSignIns = value
        case .privacySignal(let value): PrivacySignal.on = value
        case .https(let value): HTTPSFirst.on = value
        case .clickIDs(let value): ClickIDs.on = value
        case .passkeys(let value): FormRelay.passkeysOffered = value
        case .contacts(let value): FormRelay.contacts = value
        case .cards(let value): FormRelay.cards = value
        case .darkPages(let value): Dusk.shared.on = value
        case .styles(let value): SiteStyles.shared.on = value
        case .scripts(let value): UserScripts.shared.on = value
        case .autoScroll(let value): AutoScroll.on = value
        case .videoKeys(let value): VideoKeys.on = value
        case .meetPiP(let value): MeetPiP.on = value
        case .wheelGlide(let value): WheelGlide.on = value
        case .bounce(let value): Swipe.bounces = value
        case .instant(let value): Motion.instant = value
        case .snappy(let value): SwipeGlide.snappy = value
        case .swipeTaps(let value): PageView.swipeTaps = value
        case .hover(let value): HoveredLink.on = value
        case .history(let value): PageView.holdsHistory = value
        case .flicks(let value): Float.flicks = value
        case .minimizes(let value): Float.minimizes = value
        case .followCookies: Spaces.everyStore.forEach(Store.followCookies)
        case .portal(let value): CaptivePortal.shared.setEnabled(value)
        case .forgetPasswords: Vault.FillProof.forget()
        case .forgetCards: CardProof.forget()
        case .autocorrect(let value): Preferences.switchWebKit(autocorrect: value)
        case .initialAutocorrect(let value): Preferences.tellWebKit(autocorrect: value)
        case .predictions(let value): Preferences.tellWebKit(inlinePredictions: value)
        case .inspectors: Browser.coatOpenInspectors(in: Shared.windows.all)
        case .frameRate(let value): FrameRate.mode = value
        case .backspace: Web.backspaceEverywhere()
        case .tabLinks: Web.tabLinksEverywhere()
        case .mediaKeys: MediaKeysKeeper.shared.settingChanged()
        case .pictureInPicture: NativePiP.allowEverywhere()
        case .forgetPanel: SidePanelPages.shared.forgetKept()
        case .fullScreen: InWindowFullScreen.updatePages()
        case .installUpdates: Updater.shared.install()
        case .unmerge: Shared.windows.unmerge()
        case .skippedCalendars(let value): MeetingClock.shared.skipped = Set(value)
        case .meetings(let value): MeetingClock.shared.run(value)
        case .substitutions: Substitution.register()
        }
    }
}
