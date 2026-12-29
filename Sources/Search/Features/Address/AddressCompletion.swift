import AppKit

/// The two SwiftUI fields also mirror the displayed text and style their
/// selection. The tab editor needs only AppKit's normal selection.
@MainActor
protocol AddressSelection: NSTextFieldDelegate {
    var synced: String { get set }
    func acceptsCompletion(in field: NSTextField) -> Bool
    func select(from start: Int, in field: NSTextField)
}

extension AddressSelection {
    func acceptsCompletion(in field: NSTextField) -> Bool { true }
}

/// One AppKit editor can serve many fields. Remember the edit, never the
/// view tree. A result may be applied only to that same live selection.
@MainActor
struct AddressCompletion {
    private weak var field: NSTextField?
    private weak var editor: NSTextView?
    private weak var delegate: (any NSTextFieldDelegate)?
    private let text: String
    private let hadDelegate: Bool

    static let disabled = AddressCompletion()

    private init() {
        text = ""
        hadDelegate = false
    }

    init(field: NSTextField, deleting: Bool) {
        let text = field.stringValue
        guard !deleting, let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText(),
              editor.selectedRange() == NSRange(location: text.utf16.count, length: 0) else {
            self = .disabled
            return
        }
        self.field = field
        self.editor = editor
        self.text = text
        delegate = field.delegate
        hadDelegate = field.delegate != nil
    }

    func apply(_ suffix: String) -> Bool {
        let start = text.utf16.count
        guard let field, let editor, !hadDelegate || delegate != nil, field.delegate === delegate,
              field.currentEditor() === editor, field.window?.firstResponder === editor, !editor.hasMarkedText(),
              editor.string.utf16.elementsEqual(text.utf16),
              editor.selectedRange() == NSRange(location: start, length: 0) else { return false }
        let selection = delegate as? any AddressSelection
        guard selection?.acceptsCompletion(in: field) != false else { return false }
        field.stringValue = text + suffix
        if let selection {
            selection.synced = field.stringValue
            selection.select(from: start, in: field)
        } else {
            editor.selectedRange = NSRange(location: start, length: suffix.utf16.count)
        }
        return true
    }
}
