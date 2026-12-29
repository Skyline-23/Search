import AppKit
import Combine

@MainActor
protocol ExtensionDevices: AnyObject {
    var clipboard: NSPasteboard { get }
    var speech: any ExtensionSpeech { get }
    func keepAwake(display: Bool) -> AnyCancellable?
    func reportActivity()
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
