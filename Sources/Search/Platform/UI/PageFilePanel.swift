import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
enum PageFilePanel {
    static func open(_ panel: NSOpenPanel, for window: NSWindow?) -> Future<[URL], Never> {
        Future { reply in
            guard let window else {
                return reply(.success(panel.runModal() == .OK ? panel.urls : []))
            }
            panel.beginSheetModal(for: window) { result in
                reply(.success(result == .OK ? panel.urls : []))
            }
        }
    }

    static func save(_ name: String, type: UTType, in folder: URL, for window: NSWindow)
        -> AnyPublisher<URL, Never> {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = name
        panel.directoryURL = folder
        return Future<URL?, Never> { reply in
            panel.beginSheetModal(for: window) { result in
                reply(.success(result == .OK ? panel.url : nil))
            }
        }.compactMap { $0 }.eraseToAnyPublisher()
    }
}
