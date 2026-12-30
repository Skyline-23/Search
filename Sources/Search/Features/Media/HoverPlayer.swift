import Combine
import PlaybackRules
import SwiftUI

extension EnvironmentValues { @Entry var playerMotion: Namespace.ID? = nil }
enum PlayerPart { case title, icon, play, back, forward }

private struct PlayerMotion: ViewModifier {
    @Environment(\.playerMotion) private var motion
    let part: PlayerPart
    @ViewBuilder func body(content: Content) -> some View {
        if let motion { content.matchedGeometryEffect(id: part, in: motion, properties: .position, anchor: part == .title ? .leading : .center) }
        else { content }
    }
}

extension View { func playerPart(_ part: PlayerPart) -> some View { modifier(PlayerMotion(part: part)) } }

/// Expand upwards from the original row on hover; polling starts only while open.
struct HoverPlayer<Compact: View, Detail: View>: View {
    @Environment(\.searchMotion) private var uiMotion
    let height: CGFloat
    @ViewBuilder var compact: () -> Compact
    @ViewBuilder var detail: (Binding<Bool>) -> Detail
    @Environment(\.greys) private var greys
    @Namespace private var motion
    @State private var inside = false
    @State private var expanded = false
    @State private var dragging = false

    var body: some View {
        let transition: AnyTransition = uiMotion.reduced ? .identity : .opacity
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: expanded ? PlaybackCard.height : height)
            .background(expanded ? Palette.ground : .clear)
            .overlay(alignment: .bottom) { if expanded { detail($dragging).transition(transition) } }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(alignment: .bottom) { if !expanded { compact().transition(transition) } }
            .environment(\.playerMotion, motion)
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(greys.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onHover { inside = $0 }
            .task(id: inside || dragging) {
                let open = inside || dragging
                guard expanded != open else { return }
                do { try await Task.sleep(for: .milliseconds(open ? 160 : 100)) } catch { return }
                withAnimation(uiMotion.glide) { expanded = open }
            }
    }
}

struct WebPlayerDetail: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    @Binding var dragging: Bool
    @State private var media: WebPlayback?
    @State private var volumeRevision = 0
    @State private var commands = PassthroughSubject<PlaybackCommand, Never>()

    var body: some View {
        let title = media?.title ?? ""
        let artist = media?.artist ?? ""
        PlaybackCard(title: title.isEmpty ? tab.label : title,
                     subtitle: artist.isEmpty ? (tab.pageAddress?.host() ?? "") : artist,
                     icon: tab.icon, monogram: tab.monogram, paused: tab.stilled, timing: media?.timeline,
                     dragging: $dragging, controls: .web, commands: commands,
                     volume: tab.muted ? 0 : media?.volume)
            .onReceive(commands) { command in
                switch command {
                case .open: browser.goToPlayer(tab)
                case .close: tab.handPause()
                case .toggle: if tab.stilled { tab.playAgain() } else { tab.still() }
                case .seek(let seconds):
                    media?.seek(seconds)
                    media?.timeline?.seek(to: seconds)
                case .volume(let level):
                    if tab.muted && level > 0 { tab.toggleMute() }
                    volumeRevision &+= 1
                    media?.setVolume(level)
                    media?.volume = level
                case .previous, .next: break
                }
            }
            .contextMenu { Button(tab.muted ? "Unmute Tab" : "Mute Tab") { tab.toggleMute() } }
            .task(id: tab.pageAddress) {
                while !Task.isCancelled {
                    let revision = volumeRevision
                    let next = await WebPlayback.current(tab)
                    guard !Task.isCancelled else { return }
                    if !dragging && revision == volumeRevision, let next { media = next }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
    }
}

struct SpotifyPlayerDetail: View {
    @ObservedObject var player: SpotifyPlayer
    @Binding var dragging: Bool
    @State private var timing: MediaTimeline?
    @State private var commands = PassthroughSubject<PlaybackCommand, Never>()

    var body: some View {
        PlaybackCard(title: player.track?.title ?? "Spotify", subtitle: player.track?.artist ?? "",
                     icon: player.icon, monogram: "S", paused: player.pausedFromHere, timing: timing,
                     dragging: $dragging, controls: .tracks, commands: commands)
            .onReceive(commands) { command in
                switch command {
                case .open: player.activate()
                case .close: player.close()
                case .toggle: if player.pausedFromHere { player.playFromRow() } else { player.pauseFromRow() }
                case .seek(let seconds):
                    player.seekFromRow(seconds)
                    timing?.seek(to: seconds)
                case .previous: player.previousFromRow()
                case .next: player.nextFromRow()
                case .volume: break
                }
            }
            .task(id: player.track) {
                timing = nil
                while !Task.isCancelled {
                    let sample = await player.timingFromRow()
                    guard !Task.isCancelled else { return }
                    if !dragging { timing = sample }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
    }
}

struct PlaybackCard: View {
    @Environment(\.searchMotion) private var uiMotion
    @Environment(\.greys) private var greys
    let title: String
    let subtitle: String
    let icon: NSImage?
    let monogram: String
    let paused: Bool
    let timing: MediaTimeline?
    @Binding var dragging: Bool
    let controls: PlaybackControls
    let commands: PassthroughSubject<PlaybackCommand, Never>
    var volume: Double?
    @State private var preview: Double?
    @State private var showingVolume = false
    @State private var adjustment: Double?

    static let height: CGFloat = 68

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                if showingVolume, let level = adjustment ?? volume {
                    PlayerSlider(fraction: level, thumb: 10, label: "Volume",
                                 valueText: "\(Int((level * 100).rounded()))%", scale: .volume,
                             commands: commands, dragging: $dragging, preview: $adjustment)
                Text("\(Int((level * 100).rounded()))%")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(Palette.muted)
                        .frame(width: 31, alignment: .trailing)
                } else {
                    Button { commands.send(.open) } label: {
                        Text(title).font(.system(size: 13, weight: .medium))
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .playerPart(.title)
                    .help(subtitle.isEmpty ? title : title + " · " + subtitle)
                }
                if controls.canClose(paused: paused) { control("xmark", "Put Away", .close) }
            }
            .frame(height: 22)

            if let time = timing {
                let value = preview ?? time.position
                PlayerSlider(fraction: value / time.duration, thumb: dragging ? 8 : 5, fillOpacity: 0.75,
                             label: "Playback position",
                             valueText: MediaTimeline.clock(value) + " of " + MediaTimeline.clock(time.duration),
                             scale: .time(time), commands: commands, dragging: $dragging, preview: $preview)
                    .frame(height: 12)
            } else {
                Color.clear.frame(height: 12)
            }

            HStack(spacing: 0) {
                Button { commands.send(.open) } label: {
                    Mark(icon: icon, letter: monogram, size: 16).frame(width: 21, height: 22)
                }.playerPart(.icon).help("Open player")
                Spacer(minLength: 0)
                skip(forward: false).playerPart(.back)
                Spacer(minLength: 0)
                control(paused ? "play.fill" : "pause.fill", paused ? "Play" : "Pause", .toggle)
                    .playerPart(.play)
                Spacer(minLength: 0)
                skip(forward: true).playerPart(.forward)
                if volume != nil {
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(uiMotion.quick) { showingVolume.toggle() }
                    } label: { glyph(speaker, showingVolume ? "Hide volume" : "Volume") }
                    .background(showingVolume ? greys.wash : .clear, in: Circle())
                }
            }
            .frame(height: 22)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background { ZStack { Palette.ground; greys.hover } }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onDisappear { dragging = false }
    }

    private var speaker: String {
        switch adjustment ?? volume ?? 0 {
        case ...0: return "speaker.slash.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    private func skip(forward: Bool) -> some View {
        let (symbol, label) = switch (controls, forward) {
        case (.tracks, true): ("forward.end.fill", "Next track")
        case (.tracks, false): ("backward.end.fill", "Previous track")
        case (.web, true): ("goforward.10", "Forward 10 seconds")
        case (.web, false): ("gobackward.10", "Back 10 seconds")
        }
        let action = controls.skip(forward: forward, in: timing)
        return control(symbol, label, action).disabled(action == nil)
    }

    private func control(_ symbol: String, _ label: String, _ command: PlaybackCommand?) -> some View {
        Button {
            if let command { commands.send(command) }
        } label: { glyph(symbol, label) }
    }

    private func glyph(_ symbol: String, _ label: String) -> some View {
        Image(systemName: symbol).font(.system(size: symbol == "xmark" ? 12 : 13, weight: .semibold))
            .foregroundStyle(symbol == "xmark" ? Palette.muted : Palette.ink)
            .frame(width: 21, height: 22).contentShape(Rectangle())
            .help(label).accessibilityLabel(label)
    }
}

private struct PlayerSlider: View {
    let fraction: Double
    let thumb: CGFloat
    var fillOpacity: Double = 1
    let label: String
    let valueText: String
    let scale: PlaybackScale
    let commands: PassthroughSubject<PlaybackCommand, Never>
    @Binding var dragging: Bool
    @Binding var preview: Double?
    @State private var draft: Double?

    var body: some View {
        let shown = min(1, max(0, draft ?? fraction))
        GeometryReader { geo in
            let span = max(1, geo.size.width - thumb)
            let x = span * shown
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.ink.opacity(0.18)).frame(height: 3)
                Capsule().fill(Palette.ink.opacity(fillOpacity)).frame(width: x + thumb / 2, height: 3)
                Circle().fill(Palette.ink).frame(width: thumb, height: thumb).offset(x: x)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { point in
                    let value = min(1, max(0, (point.location.x - thumb / 2) / span))
                    dragging = true
                    draft = value
                    preview = scale.value(at: value)
                    if scale.live { commands.send(scale.command(at: value)) }
                }
                .onEnded { point in
                    commands.send(scale.command(at: (point.location.x - thumb / 2) / span))
                    draft = nil
                    preview = nil
                    dragging = false
                })
        }
        .overlay(alignment: .top) {
            if let draft, case .time(let time) = scale {
                Text(MediaTimeline.clock(time.target(draft)) + " / " + MediaTimeline.clock(time.duration))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Palette.ground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
                    .offset(y: -18).allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in
            commands.send(scale.step(from: preview ?? scale.value(at: fraction), forward: direction == .increment))
        }
    }
}
