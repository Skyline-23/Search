import Darwin
import Dispatch
import Foundation

enum ScreenshotDestination: Sendable {
    case system
    case folder(URL)

    /// Only a directory explicitly supplied by the test. Missing probe
    /// settings must never lead to the user's Desktop or a permission prompt.
    static func probe(in settings: UserDefaults) -> Self? {
        guard let path = settings.string(forKey: "downloads.screenshots.folder"),
              path.hasPrefix("/") else { return nil }
        return .folder(URL(fileURLWithPath: path, isDirectory: true))
    }

    var url: URL {
        switch self {
        case .system: Self.location()
        case .folder(let folder): folder
        }
    }

    /// Where the Mac saves screenshots now: its own setting, the Desktop
    /// without one, or the Desktop again if the setting names nothing there.
    static func location(_ defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.screencapture"),
                         home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let desktop = home.appendingPathComponent("Desktop", isDirectory: true)
        guard let set = defaults?.string(forKey: "location")?.trimmingCharacters(in: .whitespaces), !set.isEmpty
        else { return desktop }
        let path = (set as NSString).expandingTildeInPath
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue
        else { return desktop }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

/// A directory belongs to one run of the switch. Its first listing sets
/// the baseline. Keep the full inventory and all file metadata on this
/// utility queue, including the lookup that may ask for macOS permission.
actor ScreenshotDirectory {
    private nonisolated let queue = DispatchSerialQueue(label: "com.officecommun.search.screenshots", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var seen = Set<String>()

    func start(_ destination: ScreenshotDestination) -> (URL, FileHandle?) {
        let url = destination.url
        guard let names = contents(url) else { return (url, nil) }
        seen = names
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
        return (url, fd < 0 ? nil : FileHandle(fileDescriptor: fd, closeOnDealloc: true))
    }

    func additions(in folder: URL) -> [Keep] {
        guard let names = contents(folder) else { return [] }
        let fresh = names.subtracting(seen)
        seen = names
        var captures = [Keep]()
        for name in fresh.sorted() {
            if Task.isCancelled { return [] }
            let file = folder.appendingPathComponent(name)
            guard Self.isScreenshot(file) else { continue }
            captures.append(Keep(name: name, from: "Screenshot", path: file.path, date: Date(), address: nil))
        }
        return captures
    }

    private func contents(_ folder: URL) -> Set<String>? {
        guard !Task.isCancelled,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        return Set(names.lazy.filter { !$0.hasPrefix(".") })
    }

    /// The kinds a screenshot is saved as (⇧⌘5 › Options, or `defaults
    /// write com.apple.screencapture type`).
    static let kinds: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "pdf", "bmp"]

    static func isScreenshot(_ file: URL) -> Bool {
        guard kinds.contains(file.pathExtension.lowercased()) else { return false }
        if let marked = marked(file) { return marked }
        return named(file.lastPathComponent)
    }

    /// The mark the Mac writes on a screenshot, nil for a file without it.
    static func marked(_ file: URL) -> Bool? {
        let name = "com.apple.metadata:kMDItemIsScreenCapture"
        let size = getxattr(file.path, name, nil, 0, 0, 0)
        guard size > 0, size < 1024 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(file.path, name, $0.baseAddress, size, 0, 0) }
        guard read == size,
              let value = try? PropertyListSerialization.propertyList(from: data, format: nil)
        else { return nil }
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }

    /// How the Mac names one in the languages it is most often set to, then
    /// a date: "Screenshot 2026-11-25 at 22.33.22", "Capture d’écran
    /// 2026-11-25 à 22.33.22", and the older "Screen Shot".
    static func named(_ name: String) -> Bool {
        let prefixes = ["Screenshot ", "Screen Shot ", "Capture d’écran ", "Capture d'écran ", "Bildschirmfoto ",
                        "Captura de pantalla ", "Schermafbeelding ", "Istantanea schermo ",
                        "Skärmavbild ", "Skjermbilde ", "Skærmbillede ", "Näyttökuva ", "Zrzut ekranu ",
                        "Captura de Tela ", "Captura de ecrã ", "Снимок экрана ", "スクリーンショット ",
                        "截屏", "螢幕快照", "스크린샷 "]
        guard let prefix = prefixes.first(where: name.hasPrefix) else { return false }
        // A date follows: four digits, a dash.
        let rest = name.dropFirst(prefix.count)
        let digits = rest.prefix(5)
        return digits.count == 5 && digits.prefix(4).allSatisfy(\.isNumber) && digits.last == "-"
    }
}
