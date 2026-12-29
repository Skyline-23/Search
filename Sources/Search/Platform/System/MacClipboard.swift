import AppKit

/// Give a field, a page and its extensions the same clipboard without
/// reading it during composition or when the field gets focus.
@MainActor
protocol ClipboardSource: AnyObject {
    var board: NSPasteboard { get }
}

extension ClipboardSource {
    func copy(_ text: String) {
        let destination = board
        destination.clearContents()
        destination.setString(text, forType: .string)
    }
}

@MainActor
final class MacClipboard: ClipboardSource {
    private let name: NSPasteboard.Name?

    init(probe: String?) {
        name = probe.flatMap { $0.isEmpty ? nil : NSPasteboard.Name($0) }
    }

    private(set) lazy var board: NSPasteboard = {
        if let name { return NSPasteboard(name: name) }
        return .general
    }()
}
