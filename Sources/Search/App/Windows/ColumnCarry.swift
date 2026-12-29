import AppKit
import Combine
import SwiftUI

/// Off to another profile's space in full screen (SpaceSwipe.leave, and
/// ⌃1–⌃9 or the menu through Browser.goToSpace): the leaving column as a
/// picture, sliding out on Core Animation. The switch under it holds the
/// main thread 50–150 ms — AppKit and SwiftUI moving a live hosting view
/// between windows (Browsers.rehost) — and a glide stepped on the main
/// thread (SwipeGlide) stood still through it; the render server's spring
/// goes on. The real rows are parked out of sight under the picture the
/// same turn, so they never show as it moves away.
@MainActor
final class ColumnCarry {
    /// The column's clip with the picture in it, under way, if one is.
    private var overlay: CALayer?
    /// A picture on its way out, for the tests.
    var sliding: Bool { overlay != nil }
    /// The space shown as a picture set off, until the switch under it a
    /// turn later (afterTurn): meanwhile another go to a space acted on
    /// rows already parked and a switch not yet made, and does nothing.
    private(set) var pending: UUID?
    private var generation: UInt64 = 0

    /// Publish the origin on the next main turn, after Core Animation can
    /// display the picture. A replacement must keep its own parked rows.
    func afterTurn(_ browser: Browser) -> AnyPublisher<Browser, Never> {
        Just(generation)
            .receive(on: DispatchQueue.main)
            .compactMap { [weak self, weak browser] turn -> Browser? in
                guard let self, self.generation == turn, let before = self.pending else { return nil }
                self.pending = nil
                guard let browser, !browser.retired, !browser.tucked, browser.spaceID == before else {
                    if let overlay = self.overlay { self.remove(overlay) }
                    if let browser { self.restoreRows(of: browser) }
                    return nil
                }
                return browser
            }
            .eraseToAnyPublisher()
    }

    private func restoreRows(of browser: Browser) {
        // Not while a trade still shows its view (SpaceSwipe.rowsStayOut).
        let revealing = browser.window.flatMap(browser.windows.slot(of:))?.revealing == true
        guard !SpaceSwipe.rowsStayOut(tucked: browser.tucked, revealing: revealing) else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { browser.spaceSwipe = 0 }
    }

    /// The column's picture put over it in `browser`'s slot and sprung out
    /// `step`'s way at `speed` points a second (the fingers', signed as the
    /// rows' offset; nil from rest). False, with nothing done, unless in
    /// full screen with the column out and motion allowed: the caller then
    /// carries the rows as before.
    func start(_ browser: Browser, step: Int, speed: CGFloat?) -> Bool {
        guard browser.windows.swipes.column === self else { return false }
        let prefs = browser.prefs
        guard let window = browser.window, window.styleMask.contains(.fullScreen),
              prefs.sidebar, !browser.folded, !browser.peeking, !browser.prefs.motion.reduced,
              let slot = browser.windows.slot(of: window), let layer = slot.layer,
              let view = slot.shown.first(where: { $0.browser === browser }) else { return false }
        let width = prefs.columnWidth
        // Only the rows move, in full screen too (SwipeShift): the strip with
        // ‹ › ↻ above them and the foot below stand still, and pictured with
        // them their copies slid over the standing ones.
        var band = (y: CGFloat(0), height: slot.bounds.height)
        if let rows = browser.spaceMotion.columnRows, rows.height > 0 {
            let seen = slot.convert(rows, from: view).intersection(slot.bounds)
            if !seen.isNull, seen.height > 0 { band = (seen.minY, seen.height) }
        }
        // Less the hairline on the column's inner edge (Side): it stays put
        // under the picture, and taken along it slid across the column as a line.
        let rect = NSRect(x: prefs.sidePosition == .right ? slot.bounds.maxX - width + 1 : 0, y: band.y,
                          width: width - 1, height: band.height)
        let within = view.convert(rect, from: slot)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: within) else { return false }
        view.cacheDisplay(in: within, to: rep)
        guard let image = rep.cgImage else { return false }
        if let old = overlay { remove(old) }

        // Clipped to the column: out of it, the picture slid over the page.
        let clip = CALayer()
        clip.masksToBounds = true
        clip.zPosition = 1000
        let picture = CALayer()
        picture.contents = image
        picture.contentsScale = window.backingScaleFactor
        let spring = CASpringAnimation(keyPath: "position.x")
        spring.mass = 1
        spring.stiffness = 1156
        spring.damping = 68
        // In the spring's units, the distance a second, along the way it goes.
        spring.initialVelocity = (speed ?? 0) * CGFloat(-step) / width
        spring.duration = spring.settlingDuration
        // Left on the layer, which goes at its end: in a window off screen,
        // as the tests', the flush took it off at once.
        spring.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = rect
        picture.frame = clip.bounds
        clip.addSublayer(picture)
        layer.addSublayer(clip)
        let from = picture.position.x
        spring.fromValue = from
        spring.toValue = from - CGFloat(step) * width
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                if self?.overlay === clip { self?.remove(clip) }
            }
        }
        picture.position.x = from - CGFloat(step) * width
        picture.add(spring, forKey: "carry")
        CATransaction.commit()

        // The rows themselves out of sight under it, the same turn.
        browser.windows.swipes.slides.pause()
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { browser.spaceSwipe = SpaceSwipe.parked(browser, step: step) }
        overlay = clip
        generation &+= 1
        pending = browser.spaceID
        // On screen before the switch, a turn later, holds the main thread.
        CATransaction.flush()
        return true
    }

    /// The picture taken down if it is in `slot`: its window closing, or
    /// leaving full screen.
    func cancel(in slot: WindowSlot) {
        guard let overlay, overlay.superlayer === slot.layer else { return }
        remove(overlay)
    }

    private func remove(_ layer: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeFromSuperlayer()
        CATransaction.commit()
        if overlay === layer { overlay = nil }
    }
}
