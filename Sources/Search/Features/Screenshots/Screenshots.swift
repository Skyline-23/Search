import AppKit
import Combine
import Foundation
import SwiftUI

// The Mac's screenshots in Downloads (Settings › Downloads): one taken with
// ⇧⌘3, ⇧⌘4 or ⇧⌘5 shows at the top of the list as it lands, ready to drag
// onto a page as a finished download is (Keep.dragged), as Arc's Library
// lists them. Off unless turned on: it reads a folder of yours.
//
// Where screenshots go is the Mac's own choice (⇧⌘5 › Options › Save to,
// written as com.apple.screencapture's `location`), the Desktop unless
// moved. The folder is watched, not polled: the system says when it
// changes, and only then is it listed. Only files that arrive while the
// switch is on are added — never what was there before — and only those
// the Mac marked as a screen capture (the kMDItemIsScreenCapture it writes
// on the file), or, on a volume that keeps no such mark, named as the Mac
// names them.
//
// The Desktop and Documents are folders macOS asks you about first. Asked
// and refused, nothing is listed, and Settings says where to allow it.

@MainActor
final class Screenshots: ObservableObject {
    nonisolated static let key = "downloads.screenshots"
    /// The folder couldn't be read: macOS refused, or it isn't there.
    @Published private(set) var refused: URL?
    /// Being watched, for the bench.
    @Published private(set) var folder: URL?

    private var source: DispatchSourceFileSystemObject?
    private let destination: ScreenshotDestination?
    private var directory: ScreenshotDirectory?
    private var read: Task<Void, Never>?
    private var changedDuringRead = false
    private let captures = PassthroughSubject<Keep, Never>()
    var added: AnyPublisher<Keep, Never> { captures.eraseToAnyPublisher() }
    private var preference: AnyCancellable?

    init(destination: ScreenshotDestination?) { self.destination = destination }

    deinit {
        read?.cancel()
        source?.cancel()
    }

    func follow(_ enabled: AnyPublisher<Bool, Never>) {
        preference = enabled.sink { [weak self] in self?.watch($0) }
    }

    /// Started or stopped with the switch, and at launch.
    func watch(_ on: Bool) {
        read?.cancel()
        read = nil
        changedDuringRead = false
        directory = nil
        source?.cancel()
        source = nil
        folder = nil
        guard on, let destination else { refused = nil; return }
        let directory = ScreenshotDirectory()
        self.directory = directory
        read = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let (url, handle) = await directory.start(destination)
            guard let self, self.directory === directory else { return }
            read = nil
            guard let handle else {
                refused = url
                folder = url
                return
            }
            begin(directory, at: url, handle: handle)
        }
    }

    private func begin(_ directory: ScreenshotDirectory, at url: URL, handle: FileHandle) {
        refused = nil
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: handle.fileDescriptor,
                                                               eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let events = source?.data else { return }
            Task { @MainActor [weak self] in
                guard let self, self.directory === directory else { return }
                if !events.intersection([.rename, .delete]).isEmpty {
                    self.watch(true)
                } else {
                    self.changed(directory, at: url)
                }
            }
        }
        source.setCancelHandler { try? handle.close() }
        self.source = source
        source.resume()
        folder = url
        // Cover a file that arrived between the baseline and subscription.
        changed(directory, at: url)
    }

    private func changed(_ directory: ScreenshotDirectory, at url: URL) {
        guard self.directory === directory else { return }
        guard read == nil else { changedDuringRead = true; return }
        read = Task { [weak self] in
            // macOS writes under a hidden name first, then renames the file.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.changedDuringRead = false
            let added = await directory.additions(in: url)
            guard let self, self.directory === directory else { return }
            read = nil
            for capture in added {
                guard self.directory === directory else { return }
                captures.send(capture)
            }
            if changedDuringRead { changed(directory, at: url) }
        }
    }
}

/// Settings' switch, saying so when macOS keeps the folder from Search.
struct ScreenshotsSwitch: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var screenshots: Screenshots

    var body: some View {
        HStack(spacing: 8) {
            if prefs.screenshotsInDownloads, let folder = screenshots.refused {
                Text("Can't see \(folder.lastPathComponent): allow it in System Settings › Privacy & Security › Files and Folders")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 220, alignment: .trailing)
            }
            Switch(on: $prefs.screenshotsInDownloads)
        }
    }
}
