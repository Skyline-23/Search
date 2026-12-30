import Combine
import Foundation

/// One attempt belongs to the document that was on this tab when the
/// decision was made. Neither a navigation nor a late answer may put
/// a different page to sleep.
@MainActor
struct SleepRequest {
    private weak var browser: Browser?
    private weak var tab: Tab?
    private weak var page: PageView?
    private let delegate: ObjectIdentifier?
    private let document: UInt64
    private let touched: Date
    private let byHand: Bool
    private let typedOK: Bool
    private let quiet: Bool

    init(browser: Browser, tab: Tab, byHand: Bool, typedOK: Bool, quiet: Bool) {
        self.browser = browser
        self.tab = tab
        page = tab.built
        // A detached view can still sleep. Invalidate the work if the
        // same page is handed to another window during the write.
        delegate = tab.delegate.map(ObjectIdentifier.init)
        document = tab.documentGeneration
        touched = tab.touched
        self.byHand = byHand
        self.typedOK = typedOK
        self.quiet = quiet
    }

    func result() -> AnyPublisher<String, Never> {
        guard let tab, let browser else { return Self.reason("gone") }
        if let reason = browser.awake(because: tab, byHand: byHand) { return Self.reason(reason) }
        return tab.unsaved()
            .flatMap { edited -> AnyPublisher<String, Never> in
                if let reason = refusal(edited: edited) { return Self.reason(reason) }
                return capture()
            }
            .eraseToAnyPublisher()
    }

    private func refusal(edited: Bool) -> String? {
        guard let browser, !browser.retired, let tab else { return "gone" }
        guard tab.delegate.map(ObjectIdentifier.init) == delegate, tab.built === page, tab.documentGeneration == document,
              tab.touched == touched else { return "page changed" }
        if edited, !typedOK, !browser.savesByItself(tab) { return Browser.typedReason }
        return browser.awake(because: tab, byHand: byHand)
    }

    private static func reason(_ value: String) -> AnyPublisher<String, Never> {
        Just(value).eraseToAnyPublisher()
    }

    private func capture() -> AnyPublisher<String, Never> {
        guard let tab else { return Self.reason("gone") }
        return tab.snapshot()
            .flatMap { picture -> AnyPublisher<String, Never> in
                if let reason = refusal(edited: false) { return Self.reason(reason) }
                return tab.preparePicture(picture)
                    .flatMap { kept -> AnyPublisher<String, Never> in
                        if let reason = refusal(edited: false) { return Self.reason(reason) }
                        return preserve(picture: kept)
                    }
                    .eraseToAnyPublisher()
            }
            .eraseToAnyPublisher()
    }

    private func preserve(picture: KeptPicture?) -> AnyPublisher<String, Never> {
        guard let tab else { return Self.reason("gone") }
        // A new draft may appear while WebKit takes the picture or reads
        // storage. Only commit the snapshot after the last draft check.
        return KeptSession.capture(tab)
            .flatMap { storage in
                KeptPlace.capture(tab).map { (storage, $0) }
            }
            .flatMap { storage, place in
                tab.unsaved().map { edited in
                    if let reason = refusal(edited: edited) { return reason }
                    tab.sleepingSession = storage
                    tab.sleepingPlace = place
                    tab.sleep(picture: picture, showingConfirmation: byHand && !quiet)
                    return "asleep"
                }
            }
            .eraseToAnyPublisher()
    }
}

protocol SleepingPictureStorage: Sendable {
    func keep(_ jpeg: Data) async -> KeptPicture
}

extension Tab {
    /// Private image data never reaches the file service. Capture only the
    /// writer while the snapshot is in flight, not the tab or its window.
    func preparePicture(_ jpeg: Data?) -> Future<KeptPicture?, Never> {
        let writer = services.pictures
        return Future { [shy] reply in
            guard let jpeg else { return reply(.success(nil)) }
            guard !shy else { return reply(.success(KeptPicture(memory: jpeg))) }
            Task { reply(.success(await writer.keep(jpeg))) }
        }
    }
}
