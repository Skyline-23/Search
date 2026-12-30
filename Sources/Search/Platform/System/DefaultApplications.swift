import AppKit
import Combine

/// Only the schemes the welcome and settings screens can ask to own.
enum LinkScheme: String {
    case http, https, mailto
}

@MainActor
protocol DefaultApplications {
    var handlesWeb: Bool { get }
    var handlesMail: Bool { get }
    var mailName: String? { get }
    func request(_ scheme: LinkScheme) -> AnyPublisher<Bool, Never>
}

extension DefaultApplications {
    /// macOS confirms the two registrations separately. Keep both results
    /// in this subscription, including when the second answer arrives first.
    func requestWeb() -> AnyPublisher<Bool, Never> {
        request(.http).zip(request(.https)).map { $0 && $1 }.eraseToAnyPublisher()
    }
}

@MainActor
struct WorkspaceApplications: DefaultApplications, Motion.System {
    let workspace = NSWorkspace.shared

    private var mailApp: URL? {
        workspace.urlForApplication(toOpen: URL(string: "mailto:someone@example.com")!)
    }

    var mailName: String? {
        mailApp.map { Mail.name(of: $0) }
    }

    var handlesWeb: Bool {
        let app = workspace.urlForApplication(toOpen: URL(string: "https://example.com")!)
        return app?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    var handlesMail: Bool {
        mailApp?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    func request(_ scheme: LinkScheme) -> AnyPublisher<Bool, Never> {
        guard !Store.testing else { return Just(false).eraseToAnyPublisher() }
        return Deferred {
            Future { reply in
                Task { @MainActor in
                    do {
                        try await workspace.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme.rawValue)
                        reply(.success(true))
                    } catch {
                        reply(.success(false))
                    }
                }
            }
        }
        .receive(on: DispatchQueue.main)
        .eraseToAnyPublisher()
    }
}
