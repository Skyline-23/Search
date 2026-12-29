import WebKit

struct PageZoomState {
    fileprivate var task: Task<Void, Never>?
    fileprivate weak var picture: CALayer?
}

extension PageView {
    func stopSmartZoom() {
        guard zoomState.task != nil else { return }
        zoomState.task?.cancel()
        zoomState.task = nil
        zoomState.picture?.removeFromSuperlayer()
        zoomState.picture = nil
    }

    func smartZoom(at point: CGPoint) {
        stopSmartZoom()
        zoomState.task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.stopSmartZoom() } }
            await self.zoomBlock(at: point)
        }
    }

    private func zoomBlock(at point: CGPoint) async {
        let size = bounds.size, scale = magnification, zoom = pageZoom
        let js = PageView.smart(x: point.x / zoom, y: point.y / zoom, scale: scale, width: size.width / zoom)
        guard let text = try? await evaluateJavaScript(js, contentWorld: Web.world) as? String,
              let target = try? JSONDecoder().decode(SmartZoom.self, from: Data(text.utf8)),
              !Task.isCancelled else { return }

        // Change WebKit's scale just once. A picture holds the old view over
        // the jump to the corner and the scroll that follows it.
        let shot = WKSnapshotConfiguration()
        shot.afterScreenUpdates = false
        let before = self.pageServices.prefs.motion.reduced ? nil : try? await takeSnapshot(configuration: shot)
        guard !Task.isCancelled, allowsMagnification, bounds.size == size,
              magnification == scale, pageZoom == zoom else { return }
        if let image = before?.cgImage(forProposedRect: nil, context: nil, hints: nil), let layer {
            let picture = CALayer()
            picture.frame = layer.bounds
            picture.contents = image
            picture.zPosition = 1
            layer.addSublayer(picture)
            zoomState.picture = picture
            // Never leave a frozen page over a web process that stops answering.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak picture] in
                picture?.removeFromSuperlayer()
            }
        }

        setMagnification(target.scale, centeredAt: point)
        let scroll = "window.scrollTo({left:\(target.x), top:\(target.y), behavior:'instant'}); [scrollX, scrollY]"
        guard let origin = try? await evaluateJavaScript(scroll, contentWorld: Web.world) as? [Double], origin.count == 2,
              !Task.isCancelled, let picture = zoomState.picture else { return }

        // Animate a crop of the wider view in either direction. On the way
        // out only the new view includes the margins coming back into sight.
        // Read the actual scroll above: the page can stop short at an edge.
        let inward = target.scale > scale
        let after = inward ? nil : try? await takeSnapshot(configuration: nil)
        guard !Task.isCancelled, picture.superlayer != nil, bounds.size == size else { return }
        let image = after?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        guard inward || image != nil else { return }
        let ratio = min(scale, target.scale) / max(scale, target.scale)
        let unit = (inward ? scale : -target.scale) * zoom
        let crop = CGRect(x: (origin[0] - target.ox) * unit / size.width,
                          y: (origin[1] - target.oy) * unit / size.height,
                          width: ratio, height: ratio)
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let move = CABasicAnimation(keyPath: "contentsRect")
        move.fromValue = inward ? full : crop
        move.toValue = inward ? crop : full
        move.duration = self.pageServices.prefs.motion.light ? 0.16 : 0.24
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let image { picture.contents = image }
        picture.contentsRect = inward ? crop : full
        picture.add(move, forKey: "smartZoom")
        CATransaction.commit()
        try? await Task.sleep(for: .seconds(move.duration))
    }

    private struct SmartZoom: Decodable {
        var ox: CGFloat
        var oy: CGFloat
        var scale: CGFloat
        var x: CGFloat
        var y: CGFloat
    }

    /// Where a smart zoom should land: the scale that fits the block under
    /// the fingers to the width, and the scroll that puts it there with the
    /// tapped spot at the same height. Zoomed in already, it is the way back.
    /// Scroll positions are CSS pixels of the whole page — `window.scrollTo`
    /// moves the magnified view here even on a page whose own overflow is
    /// hidden — and they are read before the scale changes, since the
    /// change itself sends the scroll to the corner.
    static func smart(x: CGFloat, y: CGFloat, scale: CGFloat, width: CGFloat) -> String {
        """
        (function (x, y, s, W) {
          var ox = window.scrollX, oy = window.scrollY;
          var cx = x / s, cy = y / s;
          if (s > 1.05) {
            return JSON.stringify({ ox, oy, scale: 1, x: Math.max(0, ox + cx - x), y: Math.max(0, oy + cy - y) });
          }
          var el = document.elementFromPoint(cx, cy);
          if (!el) return null;
          // The innermost block wide enough to be a column of something — a
          // paragraph's column, a card, a feed — rather than the whole page's
          // layout, which is what walking up to a wide ancestor finds.
          var vw = W / s, best = null, enough = Math.max(240, vw * 0.2);
          for (var e = el; e && e !== document.documentElement; e = e.parentElement) {
            var r = e.getBoundingClientRect();
            if (r.width < 80 || r.height < 16) continue;
            var d = getComputedStyle(e).display;
            if (d === 'inline' || d === 'contents') continue;
            if (!best) best = r;
            if (r.width >= enough) { best = r; break; }
          }
          if (!best) best = el.getBoundingClientRect();
          var pad = 12;
          var target = Math.max(1, Math.min(3, W / (best.width + 2 * pad)));
          if (target < 1.15) target = Math.min(3, s * 2);
          return JSON.stringify({
            ox, oy, scale: target,
            x: Math.max(0, ox + best.left - pad),
            y: Math.max(0, oy + cy - y / target)
          });
        })(\(x), \(y), \(scale), \(width))
        """
    }
}
