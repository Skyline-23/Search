import Combine
import Foundation

/// One application's pins and folder anchors. The two files are loaded
/// independently. A change is visible in sibling windows of this app only.
@MainActor
final class PinLibrary {
    private let files: any PinFiles
    struct Change: Sendable {
        enum Scope: Sendable { case space(UUID), shared(profile: UUID) }
        let scope: Scope
        let source: ObjectIdentifier?
    }

    private let edits = PassthroughSubject<Change, Never>()
    var changes: AnyPublisher<Change, Never> { edits.eraseToAnyPublisher() }

    private var bySpace: [UUID: [PinDef]] = [:]
    private var sharedBy: [UUID: [PinDef]] = [:]
    private var loaded = false
    private var foldersBySpace: [UUID: [PinFolder]] = [:]
    private var foldersLoaded = false

    init(files: any PinFiles) {
        self.files = files
    }

    private func publish(_ scope: Change.Scope, from browser: Browser? = nil) {
        edits.send(Change(scope: scope, source: browser.map(ObjectIdentifier.init)))
    }

    func defs(_ space: UUID) -> [PinDef] {
        load()
        return bySpace[space] ?? []
    }

    /// The pins every space of a profile shows, in their order.
    func shared(_ profile: UUID) -> [PinDef] {
        load()
        return sharedBy[profile] ?? []
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let saved = files.read() {
            bySpace = saved.bySpace
            sharedBy = saved.shared
        } else {
            bySpace = files.legacy()
            save()
        }
    }

    /// A window's pins for a space, as they now are: kept, written, and
    /// passed to the other windows when they differ from what was there.
    func set(_ space: UUID, _ defs: [PinDef], from browser: Browser) {
        load()
        let old = bySpace[space] ?? []
        guard old != defs else { return }
        bySpace[space] = defs.isEmpty ? nil : defs
        // Unpinning, moving to another space, or becoming a square can
        // remove an anchor without a row drag.
        let folders = self.folders(space)
        if folders.contains(where: { $0.afterPin != nil }) {
            let removed = Set(old.lazy.filter { $0.listed == true }.map(\.id))
                .subtracting(defs.lazy.filter { $0.listed == true }.map(\.id))
            if !removed.isEmpty {
                setFolders(space, PinTree.leaving(removed, in: old, folders: folders), from: browser)
            }
        }
        save()
        publish(.space(space), from: browser)
    }

    /// The shared pins as they now are, passed to the other windows, which
    /// take them into every space they hold. True when they changed.
    @discardableResult
    func setShared(_ defs: [PinDef], from browser: Browser) -> Bool {
        load()
        let profile = browser.profileID
        guard (sharedBy[profile] ?? []) != defs else { return false }
        sharedBy[profile] = defs.isEmpty ? nil : defs
        save()
        publish(.shared(profile: profile), from: browser)
        return true
    }

    /// Pins as another Mac left them (see Sync.swift): each of `spaces`
    /// given its list and the profile its shared one, and every window
    /// told of what changed, as when another window changes them.
    func adopt(_ defs: [UUID: [PinDef]], in spaces: [UUID], shared: [PinDef], profile: UUID) {
        load()
        var changed: [UUID] = []
        for space in spaces where (bySpace[space] ?? []) != (defs[space] ?? []) {
            bySpace[space] = defs[space].flatMap { $0.isEmpty ? nil : $0 }
            changed.append(space)
        }
        let sharedChanged = (sharedBy[profile] ?? []) != shared
        if sharedChanged { sharedBy[profile] = shared.isEmpty ? nil : shared }
        guard !changed.isEmpty || sharedChanged else { return }
        save()
        for space in changed {
            publish(.space(space))
        }
        if sharedChanged {
            publish(.shared(profile: profile))
        }
    }

    /// A profile deleted: the pins its spaces all showed go with it.
    func forgetShared(of profile: UUID) {
        load()
        guard sharedBy.removeValue(forKey: profile) != nil else { return }
        save()
    }

    /// A space deleted: its pins go with it.
    func forget(_ space: UUID) {
        load()
        forgetFolders(space)
        guard bySpace.removeValue(forKey: space) != nil else { return }
        save()
    }

    private func save() {
        files.write(Pins.Archive(bySpace: bySpace, shared: sharedBy))
    }

    private func loadFolders() {
        guard !foldersLoaded else { return }
        foldersLoaded = true
        foldersBySpace = files.readFolders()
    }

    var allFolders: [UUID: [PinFolder]] {
        loadFolders()
        return foldersBySpace
    }

    func folders(_ space: UUID) -> [PinFolder] {
        loadFolders()
        return foldersBySpace[space] ?? []
    }

    /// A space's folders as they now are, kept and passed to the other
    /// windows when they changed. `always`: passed on even unchanged, for
    /// a live folder whose fetch failed, to say so in its tooltip.
    func setFolders(_ space: UUID, _ folders: [PinFolder], from browser: Browser?, always: Bool = false) {
        loadFolders()
        let folders = PinTree.sanitized(folders)
        if (foldersBySpace[space] ?? []) != folders {
            foldersBySpace[space] = folders.isEmpty ? nil : folders
            files.writeFolders(foldersBySpace)
        } else if !always {
            return
        }
        publish(.space(space), from: browser)
    }

    /// A space deleted: its folders go with it.
    private func forgetFolders(_ space: UUID) {
        loadFolders()
        guard foldersBySpace.removeValue(forKey: space) != nil else { return }
        files.writeFolders(foldersBySpace)
    }
}
