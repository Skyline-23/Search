import AppKit
import Combine

/// The inspector that requested a folder owns the subscription. A second
/// request or a closed inspector must not redirect a previous selection.
@MainActor
protocol InspectorFolders {
    func choose(_ purpose: InspectorFolder) -> AnyPublisher<URL, Never>
}

enum InspectorFolder: Equatable {
    case workspace(origin: String)
    case overrides
}

struct MacInspectorFolders: InspectorFolders {
    func choose(_ purpose: InspectorFolder) -> AnyPublisher<URL, Never> {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        switch purpose {
        case .workspace(let origin):
            panel.prompt = "Add"
            panel.message = "Add folder to workspace for \(origin)"
        case .overrides:
            panel.prompt = "Select"
            panel.message = "Select folder for overrides"
        }
        return Future<URL?, Never> { resolve in
            panel.begin { response in
                resolve(.success(response == .OK ? panel.url : nil))
            }
        }
        .handleEvents(receiveCancel: { [weak panel] in
            Task { @MainActor in
                if panel?.isVisible == true { panel?.cancel(nil) }
            }
        })
        .compactMap { $0 }
        .eraseToAnyPublisher()
    }
}
