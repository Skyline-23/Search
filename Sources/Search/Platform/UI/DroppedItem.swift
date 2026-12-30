import AppKit
import Combine

extension NSItemProvider {
    /// Start the read before returning from the drop. Only the decoded
    /// value travels from the provider's completion queue to the UI.
    @MainActor func droppedText() -> Future<String?, Never> {
        Future { resolve in
            let finish: @MainActor @Sendable (String?) -> Void = { resolve(.success($0)) }
            _ = self.loadObject(ofClass: String.self) { text, _ in
                Task { @MainActor in finish(text) }
            }
        }
    }

    @MainActor func droppedURL() -> Future<URL?, Never> {
        Future { resolve in
            let finish: @MainActor @Sendable (URL?) -> Void = { resolve(.success($0)) }
            _ = self.loadObject(ofClass: URL.self) { url, _ in
                Task { @MainActor in finish(url) }
            }
        }
    }
}
