import WebKit

/// Carries the page's scroll position back to its tab.
///
/// A content controller holds its handlers strongly, so this stands between the
/// two rather than the tab registering itself — otherwise a closed tab is kept
/// alive by the very page it was told to stop showing.
final class ScrollRelay: NSObject, WKScriptMessageHandler {
    static let name = "officeScroll"

    weak var tab: Tab?

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any] else { return }
        if let allowed = body["loadingSwipe"] as? Bool, message.frameInfo.isMainFrame {
            (message.webView as? PageView)?.allowLoadingSwipe(allowed)
        }
        if let side = body["side"] as? String {
            MainActor.assumeIsolated {
                guard let page = tab?.built else { return }
                page.reportScroll(free: side == "free", mainFrame: message.frameInfo.isMainFrame)
            }
            return
        }
        MainActor.assumeIsolated {
            guard let services = tab?.services else { return }
            services.followReadingChanges()
            let reading = services.prefs.showsReading
            let screens = body["screens"] as? Double
            if reading, let y = body["y"] as? Double, let ceiling = body["max"] as? Double {
                tab?.scrolled(to: y, of: ceiling, screens: screens)
            } else if let screens {
                tab?.measured(screens: screens)
            }
            // A page restored from WebKit's back/forward cache can have missed
            // a change to the setting while it was away.
            if body["ready"] as? Bool == true, reading {
                message.webView?.evaluateInSearch(ScrollRelay.setReading(true))
            }
        }
    }

    static func setReading(_ on: Bool) -> String {
        "window.__officeScrollReading?.(\(on));"
    }

    /// Page height is useful to the switcher even with the reading fill off.
    /// Only the fill needs a scroll listener. Its reports can force layout
    /// and wake the app's main thread, so keep them at ten per second at
    /// most and always report the last place once scrolling stops.
    static let script = """
    (function () {
      var listening = false, timer = null, frame = null, last = 0, lastSize = -1;
      var relay = window.webkit.messageHandlers.\(name);
      function height() { return document.documentElement.scrollHeight || 0; }
      function screens(height) { return height / Math.max(1, window.innerHeight); }
      function measure(ready) {
        var size = screens(height());
        var rounded = Math.round(Math.max(1, size) * 10);
        if (!ready && rounded === lastSize) return;
        lastSize = rounded;
        var message = { screens: size, ready: ready };
        if (ready) message.loadingSwipe = !!window.__officeSwipeLoading?.();
        relay.postMessage(message);
      }
      function tell() {
        var tall = height();
        var y = window.scrollY || document.documentElement.scrollTop || 0;
        relay.postMessage({ y: y, max: Math.max(1, tall - window.innerHeight), screens: screens(tall) });
      }
      function onScroll() {
        if (timer !== null || frame !== null) return;
        var wait = Math.max(0, 100 - (Date.now() - last));
        timer = setTimeout(function () {
          timer = null;
          frame = requestAnimationFrame(function () {
            frame = null;
            last = Date.now();
            tell();
          });
        }, wait);
      }
      function setReading(on) {
        if (on === listening) return;
        listening = on;
        if (on) {
          window.addEventListener('scroll', onScroll, { passive: true });
          last = Date.now();
          tell();
        } else {
          window.removeEventListener('scroll', onScroll);
          if (timer !== null) clearTimeout(timer);
          if (frame !== null) cancelAnimationFrame(frame);
          timer = frame = null;
        }
      }
      window.__officeScrollReading = setReading;
      window.addEventListener('resize', function () { measure(false); }, { passive: true });
      // Lazy content can grow the page without a resize of the window.
      var sizes = new ResizeObserver(function () { measure(false); });
      sizes.observe(document.documentElement);
      if (document.body) sizes.observe(document.body);
      window.addEventListener('pageshow', function (event) {
        if (event.persisted) { setReading(false); measure(true); }
      });
      measure(true);
    })();
    """
}
