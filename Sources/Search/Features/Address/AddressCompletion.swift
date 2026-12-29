import AppKit

/// One AppKit field editor may be reused by several controls. An answer
/// may replace the selected suffix only in the editor that requested it.
/// AppKit selections count UTF-16 code units, including during IME input.
@MainActor
struct AddressCompletion {
    private let insert: (String) -> Bool
    static let disabled = AddressCompletion { _ in false }

    private init(_ insert: @escaping (String) -> Bool) {
        self.insert = insert
    }

    init(field: NSTextField, deleting: Bool, accepts: @escaping (NSTextField) -> Bool = { _ in true },
         selected: @escaping (NSTextField, Int) -> Void) {
        let text = field.stringValue
        let start = text.utf16.count
        guard !deleting, let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText(),
              editor.selectedRange() == NSRange(location: start, length: 0) else {
            self = .disabled
            return
        }
        self.init { [weak field, weak editor] suffix in
            guard let field, let editor, accepts(field), field.currentEditor() === editor,
                  field.window?.firstResponder === editor, !editor.hasMarkedText(),
                  editor.string.utf16.elementsEqual(text.utf16),
                  editor.selectedRange() == NSRange(location: start, length: 0) else { return false }
            field.stringValue = text + suffix
            selected(field, start)
            return true
        }
    }

    func apply(_ suffix: String) -> Bool { insert(suffix) }
}
