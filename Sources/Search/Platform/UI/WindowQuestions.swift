import AppKit
import Combine
import EventDelivery

/// Sheets opened by a window or menu belong to the application that
/// requested them, including its pending answers and any test overrides.
@MainActor
final class WindowQuestions {
    private weak var windows: Browsers?
    private var window: NSWindow? { windows?.frontWindow }
    let replies = OneShotSubscriptions()

    init(windows: Browsers) {
        self.windows = windows
    }

    /// A test run's answer to `sure`, in place of a sheet that a probe
    /// started hidden can't show (`ui confirm on|off`). Never set otherwise.
    var testing: Bool?
    /// A test run's answer to `name`, typed in place of its sheet; nil asks.
    /// Never set otherwise.
    var testingName: String?

    /// `empty`: an empty name is an answer too (a bookmark's, see
    /// BookmarkCommands.rename); otherwise it is taken as no answer.
    func name(_ title: String, detail: String? = nil, placeholder: String, initial: String = "", confirm: String, empty: Bool = false) -> AnyPublisher<String, Never> {
        if let typed = testingName, Store.testing {
            let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            return Just(name).filter { empty || !$0.isEmpty }.eraseToAnyPublisher()
        }
        let alert = NSAlert()
        alert.messageText = title
        if let detail { alert.informativeText = detail }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = placeholder
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return show(alert).compactMap { ok in
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return ok && (empty || !name.isEmpty) ? name : nil
        }.eraseToAnyPublisher()
    }

    func bookmarkTabs(_ count: Int, _ roots: [Bookmark]) -> AnyPublisher<(String, Bookmark.ID?), Never> {
        let alert = NSAlert()
        alert.messageText = "Bookmark All Tabs"
        alert.informativeText = count == 1 ? "Save 1 tab in a new folder." : "Save \(count) tabs in a new folder."

        let field = NSTextField(frame: NSRect(x: 0, y: 34, width: 260, height: 24))
        field.placeholderString = "Folder name"
        field.stringValue = "Open Tabs"
        field.setAccessibilityLabel("Folder name")

        let destination = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
        destination.setAccessibilityLabel("Save in")
        destination.addItem(withTitle: "Top Level")
        for (node, depth) in Bookmarks.folders(roots) {
            let item = NSMenuItem(title: node.title, action: nil, keyEquivalent: "")
            item.indentationLevel = min(depth + 1, 15)
            item.representedObject = node.id
            destination.menu?.addItem(item)
        }
        destination.selectItem(at: 0)

        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 58))
        box.addSubview(field)
        box.addSubview(destination)
        alert.accessoryView = box
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return show(alert).compactMap { ok in
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ok, !name.isEmpty else { return nil }
            return (name, destination.selectedItem?.representedObject as? Bookmark.ID)
        }.eraseToAnyPublisher()
    }

    /// A new space's name, and whether it keeps the sign-ins the others
    /// have — for when the column isn't there to hold the card.
    /// `folder`: the bookmarks folder it is made from (SpaceFolders.swift),
    /// its name typed in already and the folder shown under the choices.
    func newSpace(folder: String?) -> AnyPublisher<(name: String, shared: Bool)?, Never> {
        let alert = NSAlert()
        alert.messageText = "New Space"
        alert.informativeText = "Its own tabs. Signed in where your other spaces are, unless it starts afresh."
        let below: CGFloat = folder == nil ? 0 : 28
        let field = NSTextField(frame: NSRect(x: 0, y: 30 + below, width: 260, height: 24))
        field.placeholderString = "Work"
        if let folder { field.stringValue = folder }
        let fresh = NSButton(checkboxWithTitle: "Start signed out, with its own cookies", target: nil, action: nil)
        fresh.frame = NSRect(x: 0, y: below, width: 260, height: 22)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56 + below))
        box.addSubview(field)
        box.addSubview(fresh)
        if let folder {
            let from = NSButton(title: folder, image: NSImage(systemSymbolName: "folder", accessibilityDescription: "Folder") ?? NSImage(),
                                target: nil, action: nil)
            from.isBordered = false
            from.imagePosition = .imageLeading
            from.isEnabled = false
            from.contentTintColor = .secondaryLabelColor
            from.frame = NSRect(x: 0, y: 0, width: 260, height: 20)
            from.alignment = .left
            from.toolTip = "Its links become pinned rows"
            box.addSubview(from)
        }
        alert.accessoryView = box
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return show(alert).map { ok in
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return ok && !name.isEmpty ? (name: name, shared: fresh.state != .on) : nil
        }.eraseToAnyPublisher()
    }

    func newBookmark(title: String, address: String, invalid: Bool) -> AnyPublisher<(String, String), Never> {
        let alert = NSAlert()
        alert.messageText = "New Bookmark"
        if invalid { alert.informativeText = "Enter an address Search can open, such as https://example.com." }

        let nameField = NSTextField(frame: NSRect(x: 0, y: 32, width: 260, height: 24))
        nameField.placeholderString = "Name (optional)"
        nameField.stringValue = title
        nameField.setAccessibilityLabel("Name")

        let addressField = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        addressField.placeholderString = "Address"
        addressField.stringValue = address
        addressField.setAccessibilityLabel("Address")

        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        box.addSubview(nameField)
        box.addSubview(addressField)
        alert.accessoryView = box
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = invalid ? addressField : nameField
        return show(alert).compactMap { ok in
            ok ? (nameField.stringValue, addressField.stringValue) : nil
        }.eraseToAnyPublisher()
    }

    /// Something to say, with nothing to answer but OK.
    func tell(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        _ = show(alert)
    }

    /// A question with more than two answers, as a sheet on the window.
    /// Publishes the button's position (0 for the first), or nil on dismissal.
    /// `destructive`: the position of the button drawn as destructive, when
    /// one is.
    func choose(_ title: String, detail: String, options: [String], destructive: Int? = nil) -> Future<Int?, Never> {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        for option in options { alert.addButton(withTitle: option) }
        if options.last == "Cancel" { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        if let destructive, alert.buttons.indices.contains(destructive) {
            alert.buttons[destructive].hasDestructiveAction = true
        }
        func answer(_ response: NSApplication.ModalResponse) -> Int? {
            switch response {
            case .alertFirstButtonReturn: return 0
            case .alertSecondButtonReturn: return 1
            case .alertThirdButtonReturn: return 2
            default: return nil
            }
        }
        return Future { resolve in
            guard let window = self.window else {
                resolve(.success(answer(alert.runModal())))
                return
            }
            alert.beginSheetModal(for: window) { resolve(.success(answer($0))) }
        }
    }

    /// `returnCancels`: Return is Cancel's, for a yes that can't be undone.
    func sure(_ title: String, detail: String, confirm: String, returnCancels: Bool = false) -> AnyPublisher<Void, Never> {
        confirmation(title, detail: detail, confirm: confirm, returnCancels: returnCancels)
            .filter { $0 }.map { _ in () }.eraseToAnyPublisher()
    }

    func confirmation(_ title: String, detail: String, confirm: String, returnCancels: Bool = false) -> Future<Bool, Never> {
        if Store.testing, let yes = testing { return Future { $0(.success(yes)) } }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let yes = alert.addButton(withTitle: confirm)
        yes.hasDestructiveAction = true
        let no = alert.addButton(withTitle: "Cancel")
        guard returnCancels else { return show(alert) }
        yes.keyEquivalent = ""
        no.keyEquivalent = "\r"
        // A button holds one key, and Cancel gave up Esc for Return: Esc is
        // caught here for it while the question is up.
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === alert.window, event.keyCode == 53 else { return event }
            no.performClick(nil)
            return nil
        }
        return show(alert, removing: escape)
    }

    func folder() -> AnyPublisher<URL, Never> {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use for This Space"
        panel.message = "Downloads in this space go here. Cancel keeps the folder it has."
        guard let window = self.window else { return Empty().eraseToAnyPublisher() }
        return Future<URL?, Never> { resolve in
            panel.beginSheetModal(for: window) { answer in
                resolve(.success(answer == .OK ? panel.url : nil))
            }
        }.compactMap { $0 }.eraseToAnyPublisher()
    }

    private func show(_ alert: NSAlert, removing monitor: Any? = nil) -> Future<Bool, Never> {
        Future { resolve in
            func finish(_ answer: NSApplication.ModalResponse) {
                if let monitor { NSEvent.removeMonitor(monitor) }
                resolve(.success(answer == .alertFirstButtonReturn))
            }
            guard let window = self.window else {
                finish(alert.runModal())
                return
            }
            alert.beginSheetModal(for: window, completionHandler: finish)
        }
    }
}
