import Foundation

/// The existing disk format and backup recovery remain available to
/// synchronous restore and migration before the first window exists.
extension Profiles {
    private nonisolated static var file: URL { Store.file("profiles.json") }

    nonisolated static func read() -> [Profile] {
        var saved: [Profile] = []
        if let data = try? Data(contentsOf: file) {
            if let list = try? JSONDecoder().decode([Profile].self, from: data) {
                saved = list
            } else {
                // Read as none, every other profile and its spaces were out
                // of reach (idea 1458): set aside, the newest copy that
                // reads brought back.
                let kept = Store.recover(file) { (try? JSONDecoder().decode([Profile].self, from: $0)) != nil }
                saved = kept.flatMap { try? JSONDecoder().decode([Profile].self, from: $0) } ?? []
            }
        }
        let personal = saved.first(where: \.isPersonal).map { Profile(id: Profile.personalID, name: $0.name, home: $0.home) } ?? .personal
        let others = saved.filter { !$0.isPersonal }
        // Where Personal stands in the file is where it was moved to; a file
        // without it (only ever written by hand) has it first.
        guard let at = saved.firstIndex(where: \.isPersonal) else { return [personal] + others }
        var list = others
        list.insert(personal, at: min(saved[..<at].filter { !$0.isPersonal }.count, list.count))
        return list
    }

    static func persist(_ snapshot: [Profile]) {
        // A list with only Personal, named as it always was, is no file at all.
        if snapshot.count == 1, snapshot[0] == .personal {
            try? FileManager.default.removeItem(at: Profiles.file)
            return
        }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: Profiles.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        Backups.before(replacing: Profiles.file, with: data.count)
        if (try? data.write(to: Profiles.file, options: .atomic)) != nil { Backups.wrote(Profiles.file, data) }
    }
}
