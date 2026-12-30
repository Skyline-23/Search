import AppKit
import Carbon
import PlaybackRules

/// The Apple events themselves, on one background queue so a slow or
/// unanswered Spotify never holds the window and only one ask is in flight.
final class SpotifyBridge: SpotifySource {
    let polls = true

    @MainActor var runningPID: pid_t? { Self.running?.processIdentifier }

    @MainActor func activate() { Self.running?.activate(options: []) }

    private let queue = DispatchQueue(label: "com.officecommun.search.spotify", qos: .utility)

    @MainActor
    private static var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: SpotifyPlayer.bundleID)
            .first { !$0.isTerminated }
    }

    func permission(pid: pid_t, ask: Bool) async -> SpotifyPermissionReply {
        await withCheckedContinuation { continuation in
            queue.async {
                // The address has to name a running app, which SpotifyBridge.running
                // checked on the main thread before this was asked.
                let target = NSAppleEventDescriptor(processIdentifier: pid)
                guard let address = target.aeDesc else {
                    continuation.resume(returning: .failed)
                    return
                }
                let status = AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, ask)
                let reply: SpotifyPermissionReply
                switch status {
                case noErr: reply = .allowed
                case OSStatus(errAEEventNotPermitted): reply = .denied
                case OSStatus(errAEEventWouldRequireUserConsent): reply = .undetermined
                case OSStatus(procNotFound): reply = .notRunning
                default: reply = .failed
                }
                continuation.resume(returning: reply)
            }
        }
    }

    func query() async -> SpotifyReply {
        await withCheckedContinuation { continuation in
            queue.async {
                let (text, error) = Self.run(Self.queryScript)
                if let error {
                    continuation.resume(returning: Self.reply(for: error))
                    return
                }
                // character id 31 separates the fields, leaving commas and
                // anything else in a song's name as it is.
                let parts = (text ?? "").components(separatedBy: "\u{1f}")
                switch parts.first {
                case "playing":
                    guard parts.count >= 3, !parts[1].isEmpty else {
                        continuation.resume(returning: .failed)
                        return
                    }
                    let artwork = parts.count > 3 && !parts[3].isEmpty ? parts[3] : nil
                    continuation.resume(returning: .playing(SpotifyTrack(title: parts[1], artist: parts[2], artworkURL: artwork)))
                case "paused":
                    continuation.resume(returning: .paused)
                case "stopped":
                    continuation.resume(returning: .stopped)
                default:
                    continuation.resume(returning: .failed)
                }
            }
        }
    }

    @MainActor func send(_ command: SpotifyCommand) {
        guard Self.running != nil else { return }
        queue.async {
            _ = Self.run(Self.script(command))
        }
    }

    private static func reply(for error: Int) -> SpotifyReply {
        switch error {
        case errAEEventNotPermitted: return .denied
        case procNotFound: return .notRunning
        default: return .failed
        }
    }

    /// Returns the script's text, or its AppleScript error number.
    private static func run(_ source: String) -> (String?, Int?) {
        guard let script = NSAppleScript(source: source) else { return (nil, nil) }
        var info: NSDictionary?
        let result = script.executeAndReturnError(&info)
        if let info {
            return (nil, (info[NSAppleScript.errorNumber] as? NSNumber)?.intValue)
        }
        return (result.stringValue, nil)
    }

    // Read timing only while the card is open. AppleScript rounds position to
    // milliseconds so locale decimal separators never affect parsing.
    static let timingScript = """
    with timeout of 2 seconds
      tell application id "com.spotify.client"
        set elapsedMS to round (player position * 1000)
        return (elapsedMS as text) & "|" & ((duration of current track) as text)
      end tell
    end timeout
    """

    static func timing(_ text: String) -> MediaTimeline? {
        let fields = text.split(separator: "|")
        guard fields.count == 2, let ms = Double(fields[0]), let duration = Double(fields[1]) else { return nil }
        return MediaTimeline(ms / 1000, duration / 1000)
    }

    func timeline() async -> MediaTimeline? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Self.run(Self.timingScript).0.flatMap(Self.timing)) }
        }
    }

    static func seekScript(_ seconds: Double) -> String {
        """
        with timeout of 2 seconds
          tell application id "com.spotify.client" to set player position to (\(Int(seconds * 1000)) / 1000)
        end timeout
        """
    }

    func seek(_ seconds: Double) { queue.async { _ = Self.run(Self.seekScript(seconds)) } }

    static let queryScript = """
    with timeout of 5 seconds
      tell application id "com.spotify.client"
        if player state is playing then
          set t to current track
          set art to ""
          try
            set art to (artwork url of t) as text
          end try
          return "playing" & (character id 31) & (name of t) & (character id 31) & (artist of t) & (character id 31) & art
        else if player state is paused then
          return "paused"
        else
          return "stopped"
        end if
      end tell
    end timeout
    """

    static func script(_ command: SpotifyCommand) -> String {
        """
        with timeout of 2 seconds
          tell application id "com.spotify.client" to \(command.rawValue)
        end timeout
        """
    }
}
