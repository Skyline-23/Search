import Foundation

/// A recovery source belongs to the root containing the files. A reader
/// for another root cannot import a backup from the running browser.
protocol ProfileFileBackups: Sendable {
    func restore(_ file: URL, reads: (Data) -> Bool) -> Data?
    func before(replacing file: URL, bytes: Int)
    func wrote(_ file: URL, _ data: Data)
}

/// The on-disk formats are shared by startup, migration and a directory.
/// Readers use a value snapshot of the order preference.
struct ProfileFiles: Sendable {
    let folder: URL
    let backups: (any ProfileFileBackups)?

    private var profiles: URL { folder.appendingPathComponent("profiles.json") }
    private var spaces: URL { folder.appendingPathComponent("spaces.json") }

    /// A broken list must not be treated as a deliberate deletion and
    /// synchronized to other devices. Prefer the latest readable backup
    /// and let the recovery adapter quarantine the damaged file (#1458).
    private func list<T: Decodable>(_ type: T.Type, in file: URL) -> [T] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        func decode(_ data: Data) -> [T]? { try? JSONDecoder().decode([T].self, from: data) }
        if let saved = decode(data) { return saved }
        return backups?.restore(file) { decode($0) != nil }.flatMap(decode) ?? []
    }

    func readProfiles() -> [Profile] {
        let saved = list(Profile.self, in: profiles)
        let personal = saved.first(where: \.isPersonal).map { Profile(id: Profile.personalID, name: $0.name, home: $0.home) } ?? .personal
        let others = saved.filter { !$0.isPersonal }
        // Where Personal stands in the file is where it was moved to; a file
        // without it (only ever written by hand) has it first.
        guard let at = saved.firstIndex(where: \.isPersonal) else { return [personal] + others }
        var list = others
        list.insert(personal, at: min(saved[..<at].filter { !$0.isPersonal }.count, list.count))
        return list
    }

    func layout(moved: Bool) -> SpaceLayout {
        let saved = list(Space.self, in: spaces)
        return SpaceLayout(saved: saved, profiles: saved.isEmpty ? [] : readProfiles(), moved: moved)
    }

    private func replace<T: Encodable>(_ snapshot: [T], at file: URL) -> Bool {
        do {
            let data = try JSONEncoder().encode(snapshot)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            backups?.before(replacing: file, bytes: data.count)
            try data.write(to: file, options: .atomic)
            backups?.wrote(file, data)
            return true
        } catch {
            return false
        }
    }

    func saveProfiles(_ snapshot: [Profile]) {
        // A list with only Personal, named as it always was, is no file at all.
        if snapshot.count == 1, snapshot[0] == .personal {
            try? FileManager.default.removeItem(at: profiles)
            return
        }
        _ = replace(snapshot, at: profiles)
    }

    func saveSpaces(_ list: [Space]) -> Bool { replace(list, at: spaces) }
}

@MainActor
struct DiskProfiles: ProfileStorage, SpaceStorage {
    let files: ProfileFiles
    let settings: UserDefaults

    func loadProfiles() -> [Profile] { files.readProfiles() }
    func saveProfiles(_ profiles: [Profile]) { files.saveProfiles(profiles) }
    func loadLayout() -> SpaceLayout { files.layout(moved: settings.bool(forKey: "spaces.orderKept")) }
    func saveSpaces(_ spaces: [Space]) -> Bool { files.saveSpaces(spaces) }
}
