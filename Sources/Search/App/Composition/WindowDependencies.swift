import WebKit

@MainActor
protocol SwitchApproval {
    var given: Bool { get }
    func grant()
    func revoke()
}

struct BenchAccess {
    let socket: URL
    let approval: any SwitchApproval
    let activity: ProcessActivity
}

struct AutomationAccess {
    let agents: AgentAccess
    let bench: BenchAccess
}

@MainActor
struct AutomationServices {
    let room: PageRoom
    let bench: Bench
    let agents: AgentControl

    init(windows: Browsers, access: AutomationAccess) {
        room = PageRoom()
        bench = Bench(windows: windows, room: room, access: access.bench)
        agents = AgentControl(windows: windows, access: access.agents, room: room)
    }
}

@MainActor
struct WindowDependencies {
    let windows: Browsers
    let draws: ViewDraws
    let tabText: TabTextMetrics
    let shown: UUID
    let profile: ProfileDependencies
    let preferences: Preferences
    let defaults: UserDefaults
    let curtain: Curtain
    let floater: Float
    let fetches: Fetches
    let pages: PageServices
    let permissions: WebPermissions
    let pageCaptures: PageCaptures
    let screenshots: Screenshots
    let linkSharing: any LinkSharing
    let routes: any ApplicationRoutes
    let shortcuts: ShortcutStore
    let contactOffers: any ContactOffering
    let menuProbe: MenuProbe?
    let meetingClock: MeetingClock
    let popovers: WindowPopovers
    let fileTransfers: TransferServices
    let automation: AutomationServices
    let signIn: SignInServices
    let addressWorker: any AddressSearching
    let pageFind: any PageFinding
    let otherDevices: any DeviceSuggestions
    let launch: FirstWindow
}

extension AppDependencies {
    func window(for record: WindowRecord?, in windows: Browsers) -> WindowDependencies {
        let shown = record?.space ?? defaults.string(forKey: "space.current").flatMap(UUID.init) ?? Space.firstID
        return WindowDependencies(windows: windows, draws: windows.draws, tabText: windows.tabText,
                                  shown: shown, profile: directory.dependencies(for: shown),
                                  preferences: preferences,
                                  defaults: defaults, curtain: tools.curtain, floater: tools.floater, fetches: tools.fetches,
                                  pages: windows.pageServices, permissions: permissions,
                                  pageCaptures: tools.captures, screenshots: tools.screenshots, linkSharing: tools.sharing,
                                  routes: tools.routes, shortcuts: tools.shortcuts, contactOffers: tools.contacts, menuProbe: tools.menuProbe,
                                  meetingClock: tools.meetings, popovers: windows.popovers,
                                  fileTransfers: fileTransfers, automation: windows.automation,
                                  signIn: signIn.window(), addressWorker: search.address(),
                                  pageFind: search.find(), otherDevices: search, launch: launch)
    }
}

extension Browsers {
    func makeWindow(record: WindowRecord?, websitePopup: Bool = false, privateWindow: Bool = false) -> Browser {
        Browser(record: record, websitePopup: websitePopup, privateWindow: privateWindow,
                dependencies: dependencies(for: record))
    }
}
