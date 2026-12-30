import AppKit
import SwiftUI

/// One frame of Performance's screenshots filmstrip.
struct DeveloperPerformanceScreenshot: Equatable {
    /// ms from the recording's start.
    let time: Double
    /// A data: URL, or bare base64, as WebKit's Screenshot record carries it.
    let imageData: String
}

/// Sample once for each recording. An automation override affects this
/// capture only, even when a second request arrives while WebKit starts.
struct DeveloperRecordingOptions: Equatable {
    static let memoryKey = "developerTools.performance.memory"
    static let samplesKey = "developerTools.performance.disableJavaScriptSamples"
    static let screenshotsKey = "developerPerformanceScreenshots"

    let memory: Bool
    let samples: Bool
    let screenshots: Bool

    init(defaults: UserDefaults, disableSamples: Bool? = nil) {
        memory = defaults.bool(forKey: Self.memoryKey)
        samples = !(disableSamples ?? defaults.bool(forKey: Self.samplesKey))
        screenshots = defaults.object(forKey: Self.screenshotsKey) as? Bool ?? true
    }
}

/// Decoded frames belong to the inspection's recording history. Use the
/// full payload as the key so a hash collision cannot display another frame.
@MainActor
final class DeveloperPerformanceScreenshots {
    private var cache: [String: NSImage] = [:]

    nonisolated static func decode(_ data: String) -> Data? {
        let base64 = data.range(of: "base64,").map { String(data[$0.upperBound...]) } ?? data
        return Data(base64Encoded: base64, options: .ignoreUnknownCharacters)
    }

    func image(_ shot: DeveloperPerformanceScreenshot) -> NSImage? {
        let key = shot.imageData
        if let image = cache[key] { return image }
        guard let bytes = Self.decode(key), let image = NSImage(data: bytes) else { return nil }
        if cache.count >= 300 { cache.removeAll() }
        cache[key] = image
        return image
    }

    /// The frames to draw along a strip `width` points wide, each `slot`
    /// points apart: for each slot, the last frame taken by its time.
    nonisolated static func strip(_ shots: [DeveloperPerformanceScreenshot], duration: Double, width: Double,
                                  slot: Double) -> [(x: Double, shot: DeveloperPerformanceScreenshot)] {
        guard !shots.isEmpty, duration > 0, width > 0, slot > 0 else { return [] }
        var result: [(Double, DeveloperPerformanceScreenshot)] = []
        var x = 0.0
        var index = 0
        while x < width {
            let time = (x + slot) / width * duration
            while index + 1 < shots.count, shots[index + 1].time <= time { index += 1 }
            if shots[index].time <= time { result.append((x, shots[index])) }
            x += slot
        }
        return result
    }
}

/// The filmstrip over Performance's overview.
struct DeveloperPerformanceFilmstrip: View, Equatable {
    let profile: DeveloperPerformanceProfile
    let images: DeveloperPerformanceScreenshots

    nonisolated static func == (a: Self, b: Self) -> Bool { a.images === b.images && a.profile == b.profile }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let first = profile.screenshots.first.flatMap { images.image($0) }
            let aspect = first.map { $0.size.width / max($0.size.height, 1) } ?? 1.6
            let slot = max(12, Double(height * aspect) + 2)
            let frames = DeveloperPerformanceScreenshots.strip(profile.screenshots, duration: profile.bounds.upperBound,
                                                                width: Double(geometry.size.width), slot: slot)
            ZStack(alignment: .topLeading) {
                ForEach(frames.indices, id: \.self) { index in
                    if let image = images.image(frames[index].shot) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .frame(width: slot - 2, height: height)
                            .border(Color.secondary.opacity(0.3), width: 0.5)
                            .offset(x: frames[index].x)
                    }
                }
            }
        }
        .clipped()
        .accessibilityElement()
        .accessibilityLabel("Screenshots")
        .accessibilityValue("\(profile.screenshots.count) screenshots")
    }
}
