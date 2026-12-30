import AppKit
import Combine
import IOKit.pwr_mgt
import UserNotifications

@MainActor
final class MacExtensionDevices: ExtensionDevices {
    /// Extensions in an application have always used one speech queue.
    private(set) lazy var speech: any ExtensionSpeech = MacExtensionSpeech()

    private let source: any ClipboardSource
    var clipboard: NSPasteboard { source.board }

    init(clipboard: any ClipboardSource) { source = clipboard }

    var fontFamilies: [String] { NSFontManager.shared.availableFontFamilies }

    func deliver(_ notice: ExtensionNotice) async {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.subtitle = notice.subtitle
        content.body = notice.body
        try? await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
    }

    func clearNotification(id: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }

    func keepAwake(display: Bool) -> AnyCancellable? {
        var assertion: IOPMAssertionID = 0
        let kind = display ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        guard IOPMAssertionCreateWithName(kind as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "An extension in Search" as CFString, &assertion) == kIOReturnSuccess else { return nil }
        return AnyCancellable { [assertion] in IOPMAssertionRelease(assertion) }
    }

    func reportActivity() {
        var assertion: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("An extension in Search" as CFString, kIOPMUserActiveLocal, &assertion)
    }
}

@MainActor
private final class MacExtensionSpeech: ExtensionSpeech {
    private lazy var speaker = NSSpeechSynthesizer()

    var isSpeaking: Bool { speaker.isSpeaking }
    var voices: [[String: Any]] {
        NSSpeechSynthesizer.availableVoices.map { voice in
            let attributes = NSSpeechSynthesizer.attributes(forVoice: voice)
            return ["voiceName": attributes[.name] as? String ?? voice.rawValue,
                    "lang": (attributes[.localeIdentifier] as? String ?? "").replacingOccurrences(of: "_", with: "-"),
                    "remote": false, "eventTypes": ["start", "end"]]
        }
    }

    func speak(_ text: String, enqueue: Bool, voice: String?, rate: Double?) {
        if !enqueue { speaker.stopSpeaking() }
        if let voice, let match = NSSpeechSynthesizer.availableVoices.first(where: {
            NSSpeechSynthesizer.attributes(forVoice: $0)[.name] as? String == voice
        }) {
            speaker.setVoice(match)
        }
        if let rate { speaker.rate = Swift.Float(180 * rate) }
        speaker.startSpeaking(text)
    }

    func stop() { speaker.stopSpeaking() }
    func pause() { speaker.pauseSpeaking(at: .immediateBoundary) }
    func resume() { speaker.continueSpeaking() }
}
