import AppKit
import Combine
import SearchPluginAPI

/// Use the same destination for a detached inspector, its dock and the
/// source editor's separate popovers. Never open a board during startup.
@MainActor
final class DeveloperClipboard: ObservableObject {
    private let source: any SearchDevToolsPasteboard

    init(source: any SearchDevToolsPasteboard) {
        self.source = source
    }

    var text: String? { source.pasteboard.string(forType: .string) }

    func copy(_ text: String, rtf: Data? = nil) {
        let board = source.pasteboard
        board.clearContents()
        if let rtf { board.setData(rtf, forType: .rtf) }
        board.setString(text, forType: .string)
    }
}

/// Original v1 hosts predate named test clipboards.
@MainActor
final class LegacyPasteboard: NSObject, SearchDevToolsPasteboard {
    var pasteboard: NSPasteboard { .general }
}
