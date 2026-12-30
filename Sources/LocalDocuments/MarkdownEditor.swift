import AppKit

/// The host alone knows whether a tab can accept keyboard focus.
@MainActor
package protocol MarkdownFocus: AnyObject {
    var acceptsEditorFocus: Bool { get }
}

/// TextKit owns selection, input methods and undo. Preview updates never
/// assign back to the text storage, even when a render finishes mid-keystroke.
@MainActor
package final class MarkdownEditor: NSObject, NSTextViewDelegate {
    package let scroll = MarkdownTextView.scrollableTextView()
    private let document: MarkdownDocument
    private let history = UndoManager()

    package init(document: MarkdownDocument) {
        self.document = document
        super.init()
        guard let view = scroll.documentView as? NSTextView else { return }
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = NSSize(width: 15, height: 17)
        view.string = document.text
        view.setAccessibilityLabel("Markdown source")
        view.delegate = self
        // Undo and redo edit the text storage too, but don't always send
        // textDidChange to this view's delegate.
        if let storage = view.textStorage {
            NotificationCenter.default.addObserver(self, selector: #selector(storageChanged(_:)),
                                                  name: NSTextStorage.didProcessEditingNotification, object: storage)
        }
    }

    package func attach(to owner: any MarkdownFocus) {
        (scroll.documentView as? MarkdownTextView)?.owner = owner
    }

    package func undoManager(for view: NSTextView) -> UndoManager? { history }

    package func reset() {
        (scroll.documentView as? NSTextView)?.string = document.text
        history.removeAllActions()
    }

    @objc private func storageChanged(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
        document.text = storage.string
    }
}

private final class MarkdownTextView: NSTextView {
    weak var owner: (any MarkdownFocus)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window,
                  owner?.acceptsEditorFocus == true else { return }
            window.makeFirstResponder(self)
        }
    }
}
