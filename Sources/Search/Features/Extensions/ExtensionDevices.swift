import AppKit
import Combine

@MainActor
protocol ExtensionDevices: AnyObject {
    var clipboard: NSPasteboard { get }
    var fontFamilies: [String] { get }
    func deliver(_ notice: ExtensionNotice) async
    func clearNotification(id: String)
    var speech: any ExtensionSpeech { get }
    func keepAwake(display: Bool) -> AnyCancellable?
    func reportActivity()
}

struct ExtensionNotice: Sendable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let body: String
}

@MainActor
protocol ExtensionSpeech: AnyObject {
    var isSpeaking: Bool { get }
    var voices: [[String: Any]] { get }
    func speak(_ text: String, enqueue: Bool, voice: String?, rate: Double?)
    func stop()
    func pause()
    func resume()
}
