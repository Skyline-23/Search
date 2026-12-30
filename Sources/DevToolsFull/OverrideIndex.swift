import Foundation

/// Contents and parsed rules from a single folder. Edits that finished
/// during traversal take precedence over whatever the enumerator saw.
struct OverrideIndex: Sendable {
    typealias File = DeveloperLocalOverrides.File

    enum Change {
        case write(String)
        case remove
    }

    enum Header {
        case parsed(DeveloperHeaderOverrides.File)
        case error(String)

        init(path: String, text: String) {
            do {
                let rules = try DeveloperHeaderOverrides.parse(text)
                let directory = (path as NSString).deletingLastPathComponent.split(separator: "/")
                    .map { String($0).removingPercentEncoding ?? String($0) }.joined(separator: "/")
                self = .parsed(.init(directory: directory, rules: rules))
            } catch {
                self = .error(error.localizedDescription)
            }
        }
    }

    private(set) var files: [File]
    private(set) var text: [String: String]
    private(set) var headers: [String: Header] = [:]

    init(files: [File] = [], text: [String: String] = [:]) {
        self.files = files.sorted(by: Self.ordered)
        self.text = text
        for file in files where file.isHeaders {
            if let content = text[file.path] { headers[file.path] = Header(path: file.path, text: content) }
        }
    }

    mutating func apply(_ change: Change, at path: String) {
        let file = File(path: path)
        switch change {
        case .write(let content):
            if !files.contains(file) {
                files.insert(file, at: files.firstIndex { Self.ordered(file, $0) } ?? files.endIndex)
            }
            text[path] = content
            if file.isHeaders { headers[path] = Header(path: path, text: content) }
        case .remove:
            files.removeAll { $0 == file }
            text[path] = nil
            headers[path] = nil
        }
    }

    private static func ordered(_ lhs: File, _ rhs: File) -> Bool {
        lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
    }
}

protocol OverrideIndexing: Sendable {
    func read(_ folder: URL) async -> OverrideIndex
}

actor OverrideReader: OverrideIndexing {
    func read(_ folder: URL) -> OverrideIndex {
        guard !Task.isCancelled else { return OverrideIndex() }
        var files: [OverrideIndex.File] = []
        var text: [String: String] = [:]
        let root = folder.standardizedFileURL.path
        // Hidden files are skipped, but for `.headers` (header overrides).
        if let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey],
                                                       options: []) {
            for case let url as URL in walker {
                guard !Task.isCancelled, files.count < 1_000 else { break }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
                if url.lastPathComponent.hasPrefix("."), url.lastPathComponent != DeveloperHeaderOverrides.fileName {
                    if values?.isDirectory == true { walker.skipDescendants() }
                    continue
                }
                guard values?.isRegularFile == true, (values?.fileSize ?? 0) <= 20_000_000 else { continue }
                let full = url.standardizedFileURL.path
                guard full.hasPrefix(root + "/") else { continue }
                let path = String(full.dropFirst(root.count + 1))
                // host/…, nothing at the top but a .headers for every host
                guard path.contains("/") || path == DeveloperHeaderOverrides.fileName else { continue }
                files.append(.init(path: path))
                if let data = try? Data(contentsOf: url), let value = String(data: data, encoding: .utf8) {
                    text[path] = value
                }
            }
        }
        return Task.isCancelled ? OverrideIndex() : OverrideIndex(files: files, text: text)
    }
}
