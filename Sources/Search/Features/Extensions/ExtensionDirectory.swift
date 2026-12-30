import ExtensionEvents
import NativeMessaging
import WebKit

/// The Web Store and update checks use the same proxy as the application.
protocol ExtensionRequests: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

/// Persistence and process integrations used by a profile's extensions.
/// A temporary application supplies its own defaults, file roots and
/// nonpersistent controllers. It does not start updates or install proxies.
@MainActor
protocol ExtensionStorage: AnyObject {
    var proxy: BrowserProxy { get }
    var startsAutomatically: Bool { get }
    var separateProfiles: Bool { get }
    var activity: any IdleSource { get }
    var requests: any ExtensionRequests { get }
    var nativeHostFolders: [URL] { get }
    var safariApplications: [URL] { get }
    func directory(for profile: UUID) -> URL
    func preferences(for profile: UUID) -> UserDefaults
    @available(macOS 15.4, *)
    func configuration(for profile: UUID) -> WKWebExtensionController.Configuration
    @available(macOS 15.4, *)
    func changed(_ owner: Extensions)
    @available(macOS 15.4, *)
    func erase(_ profile: UUID, controller: WKWebExtensionController?)
}

/// Page configurations cannot change controllers after construction.
/// Read the sharing policy once, even if the switch changes before the
/// next window opens. Profiles that share Personal never retire its owner.
@MainActor
final class ExtensionDirectory: ExtensionCommandSource, ExtensionIconSource {
    private weak var windows: Browsers?
    private let profiles: ProfileDirectory
    private let processes: PageProcesses
    private let motion: Motion
    private let storage: any ExtensionStorage
    private let devices: any ExtensionDevices
    var safariApplications: [URL] { storage.safariApplications }
    private let watch: ExtensionWatch
    private(set) lazy var indicator = RecordingIndicator(windows: windows)
    private var captureHandler: NSObject?

    @available(macOS 15.4, *)
    var capture: ExtensionCapture {
        if let handler = captureHandler as? ExtensionCapture { return handler }
        let handler = ExtensionCapture(windows: windows, indicator: indicator)
        captureHandler = handler
        return handler
    }

    let separate: Bool

    // Search also runs on macOS 14. The controller class is only available
    // from 15.4, so keep the availability boundary in this one directory.
    private var owners: [UUID: NSObject] = [:]
    @available(macOS 15.4, *)
    @MainActor private final class Surfaces: NSObject {
        let popup: ExtensionPopup
        let ports: ExtensionNative
        let fetch: ExtensionFetch
        init(settings: UserDefaults, hosts: NativeHosts, folders: [URL], motion: Motion) {
            ports = ExtensionNative(hosts: hosts, folders: folders)
            fetch = ExtensionFetch(settings: settings)
            popup = ExtensionPopup(settings: settings, motion: motion)
        }
    }

    private var surface: NSObject?

    /// A single presented popover follows the front profile in this
    /// application. Hover checks must not load a controller or a page.
    var popupIsUp: Bool {
        if #available(macOS 15.4, *) { return (surface as? Surfaces)?.popup.isUp == true }
        return false
    }

    @available(macOS 15.4, *)
    private var surfaces: Surfaces {
        if let surface = surface as? Surfaces { return surface }
        let surface = Surfaces(settings: storage.preferences(for: Profile.personalID), hosts: processes.hosts,
                               folders: storage.nativeHostFolders, motion: motion)
        self.surface = surface
        return surface
    }

    @available(macOS 15.4, *)
    var popup: ExtensionPopup { surfaces.popup }

    @available(macOS 15.4, *)
    var ports: ExtensionNative { surfaces.ports }

    init(windows: Browsers, profiles: ProfileDirectory, storage: any ExtensionStorage,
         devices: any ExtensionDevices, processes: PageProcesses, motion: Motion) {
        self.motion = motion
        self.processes = processes
        self.windows = windows
        self.profiles = profiles
        self.storage = storage
        self.devices = devices
        watch = ExtensionWatch(activity: storage.activity)
        separate = storage.separateProfiles
    }

    @available(macOS 15.4, *)
    func owner(for profile: UUID) -> Extensions {
        let id = separate ? profile : Profile.personalID
        if let owner = owners[id] as? Extensions { return owner }
        let owner = Extensions(profile: id, windows: windows, profiles: profiles,
                               storage: storage, devices: devices, separate: separate, watch: watch, popup: popup, ports: ports, fetch: surfaces.fetch,
                               processes: processes, capture: capture)
        owners[id] = owner
        return owner
    }

    func iconForMenu(_ id: String) -> NSImage? {
        guard #available(macOS 15.4, *) else { return nil }
        let profile = separate ? windows?.front?.profileID ?? Profile.personalID : Profile.personalID
        return (owners[profile] as? Extensions)?.icon(for: id)
    }

    /// Keyboard settings follow the front profile. Looking up a shortcut
    /// must not create an extension owner, scan disk or start its watchers.
    @available(macOS 15.4, *)
    func extensionCommands() -> [ShortcutStore.ExtensionCommand] {
        let profile = separate ? windows?.front?.profileID ?? Profile.personalID : Profile.personalID
        guard let owner = owners[profile] as? Extensions else { return [] }
        let names = Dictionary(owner.installed.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return owner.contexts.sorted { $0.key < $1.key }.flatMap { ext, context in
            context.commands.map {
                ShortcutStore.ExtensionCommand(id: "ext:\(ext):\($0.id)", extensionName: names[ext] ?? ext, command: $0)
            }
        }
    }

    /// The import sheet can outlive its selected profile. A missing
    /// destination must never redirect an installation to Personal.
    @available(macOS 15.4, *)
    func importTarget(_ choice: UUID?, from current: UUID) -> Extensions? {
        guard separate else { return owner(for: Profile.personalID) }
        let id = choice ?? current
        guard profiles.profiles.list.contains(where: { $0.id == id }) else { return nil }
        return owner(for: id)
    }

    @available(macOS 15.4, *)
    func attach(_ config: WKWebViewConfiguration, profile: UUID, shy: Bool) {
        guard storage.startsAutomatically else { return }
        let owner = owner(for: profile)
        if !shy || owner.contexts.values.contains(where: \.hasAccessToPrivateData) { owner.attach(config) }
    }

    /// The configuration for an extension's page, or nil for anything else.
    func configuration(for url: URL, profileID: UUID) -> WKWebViewConfiguration? {
        guard #available(macOS 15.4, *) else { return nil }
        let url = Extensions.current(url)
        guard url.scheme == Extensions.scheme else { return nil }
        guard let context = owner(for: profileID).controller.extensionContext(for: url),
              let configuration = context.webViewConfiguration else { return nil }
        ExtensionSandbox.attach(configuration, for: context)
        return configuration
    }

    @available(macOS 15.4, *)
    func ownsPages(_ scripts: WKUserContentController) -> Bool {
        owners.values.contains { ($0 as? Extensions)?.pageScripts === scripts }
    }

    @available(macOS 15.4, *)
    func forget(_ profile: UUID) {
        guard profile != Profile.personalID else { return }
        let owner = owners.removeValue(forKey: profile) as? Extensions
        owner?.retire()
        storage.erase(profile, controller: owner?.controller)
    }
}

extension Browser {
    @available(macOS 15.4, *)
    var extensionOwner: Extensions { pageServices.extensions.owner(for: profileID) }
}
