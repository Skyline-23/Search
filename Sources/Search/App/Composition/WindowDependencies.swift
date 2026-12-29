import WebKit

@MainActor
struct AutomationServices {
    let bench: Bench
    let agents: AgentControl

    init(windows: Browsers) {
        bench = Bench(windows: windows)
        agents = AgentControl(windows: windows, access: windows.application.agentAccess)
    }
}

@MainActor
struct WindowDependencies {
    let windows: Browsers
    let shown: UUID
    let profile: ProfileDependencies
    let preferences: Preferences
    let defaults: UserDefaults
    let curtain: Curtain
    let floater: Float
    let fetches: Fetches
    let pages: PageServices
    let permissions: WebPermissions
    let tools: WindowTools
    let fileTransfers: TransferServices
    let automation: AutomationServices
    let signIn: SignInServices
    let addressWorker: any AddressSearching
    let pageFind: any PageFinding
    let otherDevices: (String) -> [Suggestion]
    let launch: AppDependencies.FirstWindow
}

extension AppDependencies {
    func window(for record: WindowRecord?, in windows: Browsers) -> WindowDependencies {
        let shown = record?.space ?? defaults.string(forKey: "space.current").flatMap(UUID.init) ?? Space.firstID
        return WindowDependencies(windows: windows, shown: shown, profile: directory.dependencies(for: shown),
                                  preferences: preferences,
                                  defaults: defaults, curtain: curtain, floater: floater, fetches: fetches,
                                  pages: windows.pageServices, permissions: permissions, tools: tools,
                                  fileTransfers: fileTransfers, automation: windows.automation,
                                  signIn: signIn(), addressWorker: search.address(),
                                  pageFind: search.find(), otherDevices: search.otherDevices, launch: launch)
    }
}

extension Browsers {
    func makeWindow(record: WindowRecord?, websitePopup: Bool = false, privateWindow: Bool = false) -> Browser {
        Browser(record: record, websitePopup: websitePopup, privateWindow: privateWindow,
                dependencies: application.window(for: record, in: self))
    }
}

extension Browser {
    convenience init(record: WindowRecord?, websitePopup: Bool = false, privateWindow: Bool = false) {
        self.init(record: record, websitePopup: websitePopup, privateWindow: privateWindow,
                  dependencies: Shared.windows.application.window(for: record, in: Shared.windows))
    }
}
