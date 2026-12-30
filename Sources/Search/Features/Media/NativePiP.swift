import Combine
import Foundation
import WebKit

/// The floating video as macOS's own picture in picture, for whoever picks
/// it in Settings › General › The floating video (idea 376). Search's own
/// window (Float.swift) stays the default: it floats without a click and
/// keeps the page alive in it. This hands the playing video to WebKit's
/// picture in picture instead, the window Safari uses, with the system's
/// controls, its corners and its place across spaces.
///
/// WebKit wants a user gesture for it. A script the app runs in a page
/// counts as one (WKWebView's evaluateJavaScript is run with the gesture
/// forced), so ⇧⌘P and leaving the tab or the app can ask; a page that
/// refuses anyway says so through `answer`.
enum FloatStyle: String, CaseIterable, Identifiable {
    case search, system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: return "Search's window"
        case .system: return "Picture in picture"
        }
    }
}

enum NativePiP {
    /// A scrolled video can use system picture in picture regardless of
    /// the style chosen for the floating video button.
    static func allowed(_ style: FloatStyle, whenScrolled: Bool) -> Bool {
        style == .system || whenScrolled
    }

    /// WebKit lets a page into picture in picture on macOS only with a
    /// preference outside the public framework, off by default there (Safari
    /// turns it on). On only while something goes there (`allowed`), so
    /// otherwise nothing changes for any page; asked for first, as
    /// Web.inspector asks, and a WebKit without it answers "refused".
    static func allow(_ preferences: WKPreferences, on: Bool) {
        let set = NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")
        guard preferences.responds(to: set) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(preferences.method(for: set), to: Setter.self)(preferences, set, on)
    }

    /// Whether WebKit currently detects window occlusion for `web`.
    @MainActor static func occlusionDetectionEnabled(_ web: WKWebView) -> Bool {
        let get = NSSelectorFromString("_windowOcclusionDetectionEnabled")
        guard web.responds(to: get) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(web.method(for: get), to: Getter.self)(web, get)
    }

    /// Turn WebKit's window occlusion detection off while a page is in macOS's
    /// picture in picture so covering the browser window with another app does
    /// not demote or suspend a paused PiP page's WebContent process.
    @MainActor static func setOcclusionDetection(_ web: WKWebView, enabled: Bool) {
        let set = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard web.responds(to: set) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(web.method(for: set), to: Setter.self)(web, set, enabled)
    }

    /// The largest video playing, into picture in picture. `toggle`: one
    /// already there comes back instead. `scrolled`: one scrolled past flies
    /// out from the edge it left by (inSight). Answers "in", "out", "none" (no
    /// video playing) or "refused".
    static func script(toggle: Bool, scrolled: Bool = false) -> String {
        // Leaving a tab or the app, only a video somebody watches (see
        // Isolate.real). ⇧⌘P takes any.
        (toggle ? "" : Isolate.real) + """
        (function () {
          var toggle = \(toggle ? "true" : "false");
          var videos = document.querySelectorAll('video');
          for (var i = 0; i < videos.length; i++) {
            var v = videos[i];
            if (v.webkitPresentationMode === 'picture-in-picture') {
              if (!toggle) return 'in';
              try { v.webkitSetPresentationMode('inline'); return 'out'; } catch (e) { return 'refused'; }
            }
          }
          // Paused by WebKit as the page went out of sight counts as
          // playing (see Isolate.watch).
          var unseen = window.__officeFloatUnseen || function () { return false; };
          var only = toggle ? null : window.__officeFloatOnly;
          window.__officeFloatOnly = null;
          var best = null, area = 0;
          for (var j = 0; j < videos.length; j++) {
            var w = videos[j];
            if ((w.paused && !unseen(w)) || w.ended || w.readyState < 2) continue;
            if (only && !only(w)) continue;
            var box = w.getBoundingClientRect();
            if (box.width * box.height >= area) { area = box.width * box.height; best = w; }
          }
          // By hand, a paused video can go too, as in Safari: the largest
          // one with a picture.
          if (!best && toggle) {
            for (var k = 0; k < videos.length; k++) {
              var u = videos[k];
              if (u.readyState < 2) continue;
              var b = u.getBoundingClientRect();
              if (b.width * b.height >= area) { area = b.width * b.height; best = u; }
            }
          }
          if (!best) return 'none';
          if (!best.webkitSupportsPresentationMode || !best.webkitSupportsPresentationMode('picture-in-picture')) return 'refused';
          var undo = \(scrolled ? "(\(inSight))(best)" : "null");
          try { best.webkitSetPresentationMode('picture-in-picture'); } catch (e) { if (undo) undo(); return 'refused'; }
          if (undo) {
            window.__officePictured = best;
            best.addEventListener('webkitpresentationmodechanged', function () { setTimeout(undo, 0); }, { once: true });
            // When WebKit doesn't say that it went.
            setTimeout(undo, 1500);
          }
          return 'in';
        })();
        """
    }

    /// Moves a video out of sight to just inside the page's edge it left
    /// by, until it is in picture in picture. macOS flies picture in
    /// picture out from where WebKit says the video is, and from a place
    /// nobody can see it falls back to the screen's corner. Only `translate`
    /// moves it: nothing in the page is laid out again, and a player that
    /// clips its video keeps it out of sight. Answers the undo.
    static let inSight = """
    function (v) {
      var b = v.getBoundingClientRect(), w = window.innerWidth, h = window.innerHeight, dx = 0, dy = 0;
      if (b.left < 0 || b.width > w) dx = -b.left; else if (b.right > w) dx = w - b.right;
      if (b.top < 0 || b.height > h) dy = -b.top; else if (b.bottom > h) dy = h - b.bottom;
      if (!dx && !dy) return function () {};
      var s = v.style, was = {};
      ['translate', 'transition'].forEach(function (p) { was[p] = [s.getPropertyValue(p), s.getPropertyPriority(p)]; });
      s.setProperty('transition', 'none', 'important');
      s.setProperty('translate', dx + 'px ' + dy + 'px', 'important');
      window.__officeFlying = true;
      var done = false;
      return function () {
        if (done) return;
        done = true;
        window.__officeFlying = false;
        ['translate', 'transition'].forEach(function (p) { s.setProperty(p, was[p][0], was[p][1]); });
      };
    }
    """

    /// Back into the page, whatever is in picture in picture there.
    static let off = """
    (function () {
      var videos = document.querySelectorAll('video'), out = false;
      for (var i = 0; i < videos.length; i++) {
        if (videos[i].webkitPresentationMode === 'picture-in-picture') {
          try { videos[i].webkitSetPresentationMode('inline'); out = true; } catch (e) {}
        }
      }
      return out ? 'out' : 'none';
    })();
    """
}

extension NativePiP {
    enum Selection {
        case entered(WKFrameInfo?)
        case exited
        case refused
        case absent
    }

    /// Ask the active frame first, then the document and its other frames.
    /// Asking several at once can toggle a second video after the first wins.
    /// A refusal matters only if no later candidate accepted the request.
    @MainActor
    static func select(for handoff: VideoHandoff, frames: [WKFrameInfo?], script: String) -> AnyPublisher<Selection, Never> {
        // AsyncSequence can subscribe from a cooperative executor even
        // when the caller created this publisher on the main actor.
        frames.publisher
            .receive(on: DispatchQueue.main)
            .prefix(while: { _ in handoff.current != nil })
            .flatMap(maxPublishers: .max(1)) { frame in
                handoff.page.evaluation(script, in: frame).map { ($0 as? String, frame) }
            }
            .scan((checked: 0, result: Selection.absent)) { progress, reply in
                let next: Selection
                switch reply.0 {
                case "in": next = .entered(reply.1)
                case "out": next = .exited
                case "refused": next = .refused
                default: next = progress.result
                }
                return (progress.checked + 1, next)
            }
            .first { progress in
                switch progress.result {
                case .entered, .exited: return true
                case .absent, .refused: return progress.checked == frames.count
                }
            }
            .map(\.result)
            .replaceEmpty(with: .absent)
            .eraseToAnyPublisher()
    }
}
