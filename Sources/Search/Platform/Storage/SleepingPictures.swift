import Darwin
import Foundation

/// Each application lazily acquires one directory for its sleeping tabs.
/// File creation, crash recovery and JPEG writes run on the same I/O queue.
actor SleepingPictures: SleepingPictureStorage {
    private nonisolated let queue = DispatchSerialQueue(label: "com.officecommun.search.sleeping", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let root: URL
    private lazy var folder = PictureFolder(in: root)

    init(root: URL) {
        self.root = root
    }

    func keep(_ jpeg: Data) -> KeptPicture {
        guard let folder else { return KeptPicture(memory: jpeg) }
        let url = folder.url.appendingPathComponent(UUID().uuidString + ".jpg")
        do {
            try jpeg.write(to: url, options: .withoutOverwriting)
            return KeptPicture(file: url, folder: folder)
        } catch {
            return KeptPicture(memory: jpeg)
        }
    }
}

/// A second app may start before the first has finished with its pictures.
/// Claim the directory, once per application, until the last picture is gone.
/// A crash releases the descriptor, so the next run can reap the orphan.
private final class PictureFolder: Sendable {
    let url: URL
    private let descriptor: Int32

    init?(in root: URL) {
        let files = FileManager.default
        do {
            try files.createDirectory(at: root, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            let attributes = try files.attributesOfItem(atPath: root.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
            Self.clearOrphans(in: root)
            url = root.appendingPathComponent("run-" + UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: url, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        let fd = Self.claim(url)
        guard fd >= 0 else { return nil }
        descriptor = fd
    }

    private static func claim(_ folder: URL) -> Int32 {
        open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
    }

    private static func clearOrphans(in root: URL) {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in entries {
            let path = root.appendingPathComponent(name)
            if isPicture(name) {
                // Older builds kept their JPEGs directly under the root.
                unlink(path.path)
            } else if name.hasPrefix("run-"), UUID(uuidString: String(name.dropFirst(4))) != nil {
                let fd = claim(path)
                guard fd >= 0 else { continue }
                defer { close(fd) }
                let files = (try? FileManager.default.contentsOfDirectory(atPath: path.path)) ?? []
                for file in files where isPicture(file) {
                    unlink(path.appendingPathComponent(file).path)
                }
                rmdir(path.path)
            }
        }
    }

    private static func isPicture(_ name: String) -> Bool {
        name.hasSuffix(".jpg") && UUID(uuidString: String(name.dropLast(4))) != nil
    }

    deinit {
        rmdir(url.path)
        close(descriptor)
    }
}

// A sleeping tab's picture lives in a file, not in memory.
//
// A tab asleep keeps a picture of its page at the screen's pixels, to cover
// the stage while the page is rebuilt and for the tab switcher: a JPEG of
// 350 KB for a plain article and 2 MB for a page of photos. Held in memory,
// 30 sleeping tabs added 36 MB to the app; the hundreds a week of use leaves
// asleep added up to a good part of its footprint. A file in the temporary
// folder costs the app none of it, and is read back only for the moment the
// tab wakes or the switcher draws it. A private tab's stays in memory, so
// nothing of one is written down; so does one whose file couldn't be written.
// The file goes with the picture, and any left by a run that didn't end well
// are cleared when a later run writes its first picture.
final class KeptPicture: Sendable {
    private enum Storage {
        case memory(Data)
        case disk(URL, PictureFolder)
    }

    private let storage: Storage

    init(memory: Data) { storage = .memory(memory) }

    fileprivate init(file: URL, folder: PictureFolder) { storage = .disk(file, folder) }

    var bytes: Data? {
        switch storage {
        case .memory(let data): data
        case .disk(let file, _): try? Data(contentsOf: file)
        }
    }

    var path: String? {
        if case .disk(let file, _) = storage { return file.path }
        return nil
    }

    var isOnDisk: Bool {
        if case .disk = storage { return true }
        return false
    }

    deinit {
        if case .disk(let file, _) = storage { unlink(file.path) }
    }
}
