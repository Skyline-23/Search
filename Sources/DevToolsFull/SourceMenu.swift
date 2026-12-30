import AppKit
import Combine

/// A menu item carries a value, never a closure over the document or its host.
/// The editor withdraws its subscription when it switches documents.
@MainActor
final class SourceMenu: NSObject {
    enum Command {
        typealias Breakpoint = DeveloperDebugger.Breakpoint

        case watch(String), evaluate(String), run, pretty
        case quickOpen(String), find, reveal, open(URL), copy(String)
        case saveAs(String), save, overrideContent
        case map(DeveloperSourceMaps.Destination), ignore(Bool)
        case resume(Int), remove([Breakpoint.ID]), enable([Breakpoint.ID], Bool)
        case edit(Int, Breakpoint.Kind), toggle(Int), neverPause(Int), clearProfile
    }

    private let choices = PassthroughSubject<Command, Never>()
    var selected: AnyPublisher<Command, Never> { choices.eraseToAnyPublisher() }

    func item(_ title: String, _ command: Command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose), keyEquivalent: "")
        item.target = self
        item.representedObject = command
        return item
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard item.target === self, let command = item.representedObject as? Command else { return }
        choices.send(command)
    }
}
